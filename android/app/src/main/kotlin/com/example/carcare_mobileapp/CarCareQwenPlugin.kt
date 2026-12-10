package com.example.carcare_mobileapp

import android.content.Context
import android.app.Activity
import android.app.ActivityManager
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.Process
import android.system.Os
import io.flutter.FlutterInjector
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.io.InterruptedIOException
import java.io.InputStream
import java.net.URL
import javax.net.ssl.HttpsURLConnection
import java.security.MessageDigest
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicLong

/** Offline inference transport. Dart owns evidence, policy, validation and fallback. */
class CarCareQwenPlugin(context: Context, messenger: BinaryMessenger) :
    MethodChannel.MethodCallHandler, AutoCloseable {
    private val appContext = context.applicationContext
    private val activity = context as? Activity
    private var importResult: MethodChannel.Result? = null
    private val main = Handler(Looper.getMainLooper())
    private val channel = MethodChannel(messenger, "carcare/qwen")
    private val worker = ThreadPoolExecutor(
        1, 1, 0L, TimeUnit.MILLISECONDS, ArrayBlockingQueue<Runnable>(2),
        { task -> Thread(task, "carcare-qwen").apply { isDaemon = true } },
        ThreadPoolExecutor.AbortPolicy(),
    )
    private val busy = AtomicBoolean(false)
    private val unloading = AtomicBoolean(false)
    private val closed = AtomicBoolean(false)
    private val cancelled = AtomicBoolean(false)
    private val operations = AtomicLong(0)
    private val platformReason: String? = when {
        Build.VERSION.SDK_INT < 28 -> "requires_android_9_or_later"
        !Build.SUPPORTED_ABIS.contains("arm64-v8a") || !Process.is64Bit() -> "requires_arm64"
        else -> null
    }
    @Volatile private var handle = 0L
    @Volatile private var nativeReady = false
    @Volatile private var runtimeUnavailable = false
    @Volatile private var activeRequestId: String? = null
    @Volatile private var activeOperation = 0L
    @Volatile private var lastReason: String? = "not_loaded"

    init { channel.setMethodCallHandler(this) }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "status" -> result.success(status())
            "install" -> launch(result) { verifiedModel(); null }
            "importModel" -> {
                if (activity == null || importResult != null || busy.get() || unloading.get() || handle != 0L) {
                    result.error("busy", "Unload the model before importing", null)
                } else {
                    importResult = result
                    try {
                        activity.startActivityForResult(Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                            addCategory(Intent.CATEGORY_OPENABLE)
                            type = "*/*"
                        }, IMPORT_REQUEST)
                    } catch (_: Throwable) {
                        importResult = null
                        result.error("import_failed", "The Android file picker is unavailable", null)
                    }
                }
            }
            "downloadModel" -> {
                val url = call.argument<String>("url")
                val uri = try { Uri.parse(url) } catch (_: Throwable) { null }
                if (uri == null || uri.scheme != "https" || uri.host.isNullOrBlank() || uri.userInfo != null || handle != 0L) {
                    result.error("invalid_download", "Unload the model and use an HTTPS URL without credentials", null)
                } else launch(result) {
                    val connection = URL(url).openConnection() as HttpsURLConnection
                    connection.connectTimeout = 15000
                    connection.readTimeout = 15000
                    connection.instanceFollowRedirects = false
                    try {
                        if (connection.responseCode != 200) throw IOException("download_failed")
                        if (connection.contentLengthLong > MODEL_BYTES) throw IOException("model_integrity")
                        verifiedModel { connection.inputStream }
                        null
                    } finally { connection.disconnect() }
                }
            }
            "load" -> {
                if (handle != 0L && !unloading.get() && !closed.get()) {
                    result.success(mapOf("loaded" to true, "modelId" to MODEL_ID))
                } else {
                    launch(result) {
                        val memory = ActivityManager.MemoryInfo()
                        (appContext.getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager).getMemoryInfo(memory)
                        if (memory.lowMemory || memory.availMem < MODEL_BYTES + 256L * 1024 * 1024) throw IOException("low_memory")
                        val modelFile = verifiedModel()
                        checkCancellation()
                        if (!nativeReady) {
                            try {
                                System.loadLibrary("carcare_qwen")
                                nativeReady = true
                            } catch (error: UnsatisfiedLinkError) {
                                runtimeUnavailable = true
                                lastReason = "native_runtime_unavailable"
                                throw error
                            }
                        }
                        val loaded = nativeLoad(modelFile.absolutePath)
                        if (loaded == 0L) throw IOException("Native model loading failed")
                        if (closed.get() || unloading.get() || cancelled.get()) {
                            nativeDestroy(loaded)
                            throw InterruptedIOException("Request cancelled")
                        }
                        handle = loaded
                        lastReason = null
                        mapOf("loaded" to true, "modelId" to MODEL_ID)
                    }
                }
            }
            "generate" -> {
                val prompt = call.argument<String>("prompt")
                val requestId = call.argument<String>("requestId")
                val rawLimit = call.argument<Any>("maxTokens") ?: 128
                val limit = if (rawLimit is Int || rawLimit is Long) (rawLimit as Number).toLong() else 0L
                if (prompt.isNullOrBlank() || prompt.length > 16384 ||
                    requestId == null || !REQUEST_ID.matches(requestId) || limit !in 1L..512L
                ) {
                    result.error("invalid_request", "A bounded prompt, request ID and token limit are required", null)
                } else if (handle == 0L) {
                    result.error("not_loaded", "The offline model is not loaded", null)
                } else {
                    launch(result, requestId) { operation ->
                        checkCancellation()
                        val current = handle
                        if (current == 0L) throw IOException("The offline model is not loaded")
                        val text = nativeGenerate(current, prompt, limit.toInt(), operation)
                        checkCancellation()
                        mapOf("text" to text, "requestId" to requestId)
                    }
                }
            }
            "cancel" -> {
                importResult?.error("cancelled", "Model import cancelled", null)
                importResult = null
                val requested = call.argument<String>("requestId")
                if (requested == null || requested == activeRequestId) {
                    cancelled.set(true)
                    signalNativeCancel()
                }
                result.success(null)
            }
            "unload" -> {
                cancelled.set(true)
                signalNativeCancel()
                queueUnload(result)
            }
            else -> result.notImplemented()
        }
    }

    private fun status(): Map<String, Any?> = mapOf(
        "supported" to (platformReason == null && !runtimeUnavailable && !closed.get()),
        "loaded" to (handle != 0L && !unloading.get() && !closed.get()),
        "modelId" to MODEL_ID,
        "busy" to (busy.get() || unloading.get()),
        "installed" to modelTarget().let { it.isFile && it.length() == MODEL_BYTES },
        "freeBytes" to appContext.noBackupFilesDir.usableSpace,
        "requiredBytes" to (MODEL_BYTES + 8L * 1024L * 1024L),
        "deviceModel" to Build.MODEL,
        "reason" to when {
            closed.get() -> "closed"
            platformReason != null -> platformReason
            runtimeUnavailable -> "native_runtime_unavailable"
            unloading.get() -> "unloading"
            busy.get() && handle == 0L -> "loading"
            else -> lastReason
        },
    )

    private fun launch(result: MethodChannel.Result, requestId: String? = null, task: (Long) -> Any?) {
        if (closed.get() || platformReason != null || runtimeUnavailable) {
            result.error("unsupported", "Offline inference is unavailable on this runtime", null)
            return
        }
        if (unloading.get() || !busy.compareAndSet(false, true)) {
            result.error("busy", "Another offline model operation is in progress", null)
            return
        }
        cancelled.set(false)
        val operation = if (requestId == null) 0L else operations.incrementAndGet()
        activeRequestId = requestId
        activeOperation = operation
        try {
            worker.execute {
                try {
                    checkCancellation()
                    val value = task(operation)
                    val completedCancelled = cancelled.get()
                    main.post {
                        if (closed.get()) result.error("closed", "Offline inference was closed", null)
                        else if (completedCancelled) result.error("cancelled", "Request cancelled", null)
                        else result.success(value)
                    }
                } catch (error: Throwable) {
                    val isCancelled = cancelled.get() || closed.get() || error is InterruptedIOException
                    val known = setOf("low_memory", "insufficient_storage", "model_integrity", "download_failed")
                    val code = if (isCancelled) "cancelled" else if (error is OutOfMemoryError) "low_memory" else if (error.message in known) error.message!! else if (requestId == null) "load_failed" else "inference_failed"
                    if (!isCancelled && !runtimeUnavailable) lastReason = code
                    main.post { result.error(code, if (isCancelled) "Request cancelled" else "Offline inference could not complete", null) }
                } finally {
                    activeRequestId = null
                    activeOperation = 0L
                    busy.set(false)
                }
            }
        } catch (_: RejectedExecutionException) {
            activeRequestId = null
            activeOperation = 0L
            busy.set(false)
            result.error("closed", "Offline inference is closing", null)
        }
    }

    private fun signalNativeCancel() {
        val current = handle
        val operation = activeOperation
        if (nativeReady && current != 0L && operation != 0L) {
            try { nativeCancel(current, operation) } catch (_: Throwable) { /* Worker still discards cancelled output. */ }
        }
    }

    private fun queueUnload(result: MethodChannel.Result?) {
        if (!unloading.compareAndSet(false, true)) {
            result?.success(null)
            return
        }
        try {
            worker.execute {
                try {
                    val old = handle
                    handle = 0L
                    if (nativeReady && old != 0L) nativeDestroy(old)
                    lastReason = "not_loaded"
                    if (result != null) main.post { result.success(null) }
                } catch (_: Throwable) {
                    if (result != null) main.post { result.error("unload_failed", "Offline inference could not unload", null) }
                } finally {
                    unloading.set(false)
                }
            }
        } catch (_: RejectedExecutionException) {
            unloading.set(false)
            result?.error("closed", "Offline inference is closing", null)
        }
    }

    private fun checkCancellation() {
        if (cancelled.get() || closed.get() || unloading.get()) throw InterruptedIOException("Request cancelled")
    }

    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != IMPORT_REQUEST) return false
        val result = importResult ?: return true
        importResult = null
        val uri = data?.data
        if (resultCode != Activity.RESULT_OK || uri == null) {
            result.error("cancelled", "Model import cancelled", null)
        } else launch(result) {
            verifiedModel { appContext.contentResolver.openInputStream(uri) ?: throw IOException("import_failed") }
            null
        }
        return true
    }

    private fun modelTarget() = File(File(appContext.noBackupFilesDir, "carcare_models"), "$MODEL_SHA.gguf")

    private fun verifiedModel(source: (() -> InputStream)? = null): File {
        val loader = FlutterInjector.instance().flutterLoader()
        val manifest = appContext.assets.open(loader.getLookupKeyForAsset(MANIFEST_ASSET)).use { input ->
            val bytes = ByteArrayOutputStream()
            val buffer = ByteArray(4096)
            while (true) {
                val count = input.read(buffer)
                if (count < 0) break
                if (bytes.size() + count > 16384) throw IOException("Model manifest is too large")
                bytes.write(buffer, 0, count)
            }
            JSONObject(bytes.toString(Charsets.UTF_8.name()))
        }
        if (manifest.getString("model_id") != MODEL_ID || manifest.getString("model_asset") != MODEL_ASSET ||
            manifest.getLong("bytes") != MODEL_BYTES || manifest.getString("sha256").lowercase() != MODEL_SHA
        ) throw IOException("Model manifest identity mismatch")
        val directory = File(appContext.noBackupFilesDir, "carcare_models")
        if (!directory.isDirectory && !directory.mkdirs()) throw IOException("Model storage is unavailable")
        val target = File(directory, "$MODEL_SHA.gguf")
        if (source == null && target.isFile && target.length() == MODEL_BYTES && hashFile(target) == MODEL_SHA) return target
        if (directory.usableSpace < MODEL_BYTES + 8L * 1024L * 1024L) throw IOException("insufficient_storage")
        val temporary = File.createTempFile("$MODEL_SHA.", ".part", directory)
        try {
            val digest = MessageDigest.getInstance("SHA-256")
            var total = 0L
            (source?.invoke() ?: appContext.assets.open(loader.getLookupKeyForAsset(MODEL_ASSET))).use { input ->
                FileOutputStream(temporary).use { output ->
                    val buffer = ByteArray(65536)
                    while (true) {
                        checkCancellation()
                        val count = input.read(buffer)
                        if (count < 0) break
                        total += count
                        if (total > MODEL_BYTES) throw IOException("model_integrity")
                        digest.update(buffer, 0, count)
                        output.write(buffer, 0, count)
                    }
                    output.fd.sync()
                }
            }
            if (total != MODEL_BYTES || hex(digest.digest()) != MODEL_SHA) throw IOException("model_integrity")
            checkCancellation()
            Os.rename(temporary.absolutePath, target.absolutePath)
            return target
        } finally {
            temporary.delete()
        }
    }

    private fun hashFile(file: File): String {
        val digest = MessageDigest.getInstance("SHA-256")
        file.inputStream().use { input ->
            val buffer = ByteArray(65536)
            while (true) {
                checkCancellation()
                val count = input.read(buffer)
                if (count < 0) break
                digest.update(buffer, 0, count)
            }
        }
        return hex(digest.digest())
    }

    private fun hex(bytes: ByteArray): String = bytes.joinToString("") { "%02x".format(it.toInt() and 0xff) }

    override fun close() {
        if (!closed.compareAndSet(false, true)) return
        channel.setMethodCallHandler(null)
        importResult?.error("closed", "Model import closed", null)
        importResult = null
        cancelled.set(true)
        signalNativeCancel()
        queueUnload(null)
        worker.shutdown()
    }

    private external fun nativeLoad(path: String): Long
    private external fun nativeGenerate(handle: Long, prompt: String, maxTokens: Int, operationId: Long): String
    private external fun nativeCancel(handle: Long, operationId: Long)
    private external fun nativeDestroy(handle: Long)

    companion object {
        const val MODEL_ID = "carcare-vehicle-chat-q4-v1"
        private const val IMPORT_REQUEST = 4813
        private const val MODEL_ASSET = "assets/ai/carcare-vehicle-chat-q4_k_m.gguf"
        private const val MANIFEST_ASSET = "assets/ai/model_manifest.json"
        private const val MODEL_BYTES = 397807520L
        private const val MODEL_SHA = "d1018fe187c56f661b765b36b483dccfa438215970985d5821d7d5702eb3fc0d"
        private val REQUEST_ID = Regex("[A-Za-z0-9_-]{1,64}")
    }
}
