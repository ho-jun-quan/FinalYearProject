package com.example.carcare_mobileapp

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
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
}
