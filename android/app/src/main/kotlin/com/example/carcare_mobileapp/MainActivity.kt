package com.example.carcare_mobileapp

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import android.content.Intent
import android.net.Uri
import android.content.ActivityNotFoundException

class MainActivity : FlutterActivity() {
    private var qwenPlugin: CarCareQwenPlugin? = null

    @Deprecated("Android activity result bridge for the local GGUF picker")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (qwenPlugin?.onActivityResult(requestCode, resultCode, data) == true) return
        super.onActivityResult(requestCode, resultCode, data)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "carcare/navigation")
            .setMethodCallHandler { call, result ->
                if (call.method != "navigate") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                val lat = call.argument<Number>("latitude")?.toDouble()
                val lon = call.argument<Number>("longitude")?.toDouble()
                val app = call.argument<String>("app")
                if (lat == null || lon == null || !lat.isFinite() || !lon.isFinite() ||
                    lat !in -90.0..90.0 || lon !in -180.0..180.0 || app !in listOf("waze", "google")) {
                    result.success(false)
                    return@setMethodCallHandler
                }
                val uri = if (app == "waze") "waze://?ll=$lat,$lon&navigate=yes" else "google.navigation:q=$lat,$lon&mode=d"
                val intent = Intent(Intent.ACTION_VIEW, Uri.parse(uri))
                    .setPackage(if (app == "waze") "com.waze" else "com.google.android.apps.maps")
                try {
                    startActivity(intent)
                    result.success(true)
                } catch (_: ActivityNotFoundException) {
                    result.success(false)
                } catch (_: SecurityException) {
                    result.success(false)
                }
            }
        qwenPlugin?.close()
        qwenPlugin = CarCareQwenPlugin(this, flutterEngine.dartExecutor.binaryMessenger)
        val preferences = getSharedPreferences("obd_protocol_selector", MODE_PRIVATE)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "carcare/protocol_selection")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "read" -> result.success(preferences.getString("profile_id", null))
                    "write" -> {
                        val id = call.argument<String>("id")
                        if (id.isNullOrBlank()) {
                            result.error("invalid_id", "A profile ID is required", null)
                        } else {
                            preferences.edit().putString("profile_id", id).apply()
                            result.success(null)
                        }
                    }
                    else -> result.notImplemented()
                }
            }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        qwenPlugin?.close()
        qwenPlugin = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun onDestroy() {
        qwenPlugin?.close()
        qwenPlugin = null
        super.onDestroy()
    }
}
