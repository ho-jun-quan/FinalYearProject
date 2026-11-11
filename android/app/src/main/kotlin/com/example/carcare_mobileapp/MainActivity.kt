package com.example.carcare_mobileapp

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import android.content.Intent

class MainActivity : FlutterActivity() {
    private var qwenPlugin: CarCareQwenPlugin? = null

    @Deprecated("Android activity result bridge for the local GGUF picker")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (qwenPlugin?.onActivityResult(requestCode, resultCode, data) == true) return
        super.onActivityResult(requestCode, resultCode, data)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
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
