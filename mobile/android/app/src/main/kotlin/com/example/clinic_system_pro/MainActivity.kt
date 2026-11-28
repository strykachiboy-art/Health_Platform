package com.example.clinic_system_pro

import android.os.Bundle
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        super.onCreate(savedInstanceState)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger,
            "clinic_system_pro/protected_media").setMethodCallHandler { call, result ->
            if (call.method == "isProtected") {
                result.success((window.attributes.flags and WindowManager.LayoutParams.FLAG_SECURE) != 0)
            } else {
                result.notImplemented()
            }
        }
    }
}
