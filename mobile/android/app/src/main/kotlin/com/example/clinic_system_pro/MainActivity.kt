package com.example.clinic_system_pro

import android.os.Bundle
import android.content.Intent
import android.content.pm.ApplicationInfo
import android.net.Uri
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var gpsBridge: AmbulanceGpsBridge? = null
    override fun onResume() {
        super.onResume()
        gpsBridge?.resume()
    }
    override fun onPause() {
        gpsBridge?.pause()
        super.onPause()
    }
    override fun onDestroy() {
        gpsBridge?.pause()
        gpsBridge = null
        super.onDestroy()
    }
    override fun onCreate(savedInstanceState: Bundle?) {
        window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        super.onCreate(savedInstanceState)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        gpsBridge?.pause()
        val gps = AmbulanceGpsBridge(this)
        gpsBridge = gps
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger,
            "clinic_system_pro/ambulance_gps").setMethodCallHandler { call, result -> gps.handle(call, result) }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger,
            "clinic_system_pro/requester_dialer").setMethodCallHandler { call, result ->
            if ((applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE) == 0) {
                result.error("staged_only", "Dialer unavailable", null)
            } else if (call.method != "openDialer") {
                result.notImplemented()
            } else {
                val phone = call.argument<String>("phone")
                if (phone == null || !Regex("[+][1-9][0-9]{7,14}").matches(phone)) {
                    result.error("invalid_contact", "Invalid phone", null)
                } else {
                    try {
                        startActivity(Intent(Intent.ACTION_DIAL, Uri.fromParts("tel", phone, null)))
                        result.success(true)
                    } catch (_: Exception) {
                        result.error("dialer_unavailable", "Dialer unavailable", null)
                    }
                }
            }
        }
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
