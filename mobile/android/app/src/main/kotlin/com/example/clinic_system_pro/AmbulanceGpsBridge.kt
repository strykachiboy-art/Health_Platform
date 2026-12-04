package com.example.clinic_system_pro

import android.Manifest
import android.content.Context
import android.content.pm.ApplicationInfo
import android.content.pm.PackageManager
import android.location.Location
import android.location.LocationListener
import android.location.LocationManager
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import io.flutter.plugin.common.MethodChannel

/** Debug-only, foreground one-shot GPS. No location cache or background service. */
internal class AmbulanceGpsBridge(private val activity: MainActivity) {
    private val handler = Handler(Looper.getMainLooper())
    private val manager = activity.getSystemService(Context.LOCATION_SERVICE) as LocationManager
    private var listener: LocationListener? = null
    private var pending: MethodChannel.Result? = null
    private var resumed = false
    private val timeout = Runnable { finish(null, "timeout") }

    fun resume() { resumed = true }
    fun pause() { resumed = false; finish(null, "paused") }
    private fun allowed(): Boolean =
        activity.checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION) == PackageManager.PERMISSION_GRANTED

    fun handle(call: io.flutter.plugin.common.MethodCall, result: MethodChannel.Result) {
        if ((activity.applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE) == 0) {
            result.error("held", "GPS unavailable", null); return
        }
        when (call.method) {
            "permission" -> result.success(resumed && allowed())
            "requestPermission" -> {
                if (resumed && !allowed()) {
                    activity.requestPermissions(arrayOf(Manifest.permission.ACCESS_FINE_LOCATION,
                        Manifest.permission.ACCESS_COARSE_LOCATION), 9614)
                }
                result.success(null)
            }
            "cancel" -> { finish(null, "cancelled"); result.success(null) }
            "fix" -> {
                if (!resumed || !allowed() || pending != null) {
                    result.error("denied", "GPS unavailable", null); return
                }
                try {
                    if (!manager.isProviderEnabled(LocationManager.GPS_PROVIDER)) {
                        result.error("disabled", "GPS unavailable", null); return
                    }
                    pending = result
                    val requestedAt = System.currentTimeMillis()
                    val current = object : LocationListener {
                        override fun onLocationChanged(location: Location) {
                            if (listener !== this || !resumed || !allowed()) return
                            val age = System.currentTimeMillis() - location.time
                            val monotonicAge = SystemClock.elapsedRealtimeNanos() - location.elapsedRealtimeNanos
                            @Suppress("DEPRECATION")
                            if (location.isFromMockProvider || age < -5000 || age > 10000 ||
                                location.time < requestedAt - 1000 || monotonicAge < 0 || monotonicAge > 10000000000L || !location.hasAccuracy()) return
                            finish(mapOf("latitude" to location.latitude,
                                "longitude" to location.longitude,
                                "accuracy_m" to location.accuracy.toDouble(),
                                "captured_ms" to location.time), null)
                        }
                        override fun onProviderDisabled(provider: String) { if (listener === this) finish(null, "disabled") }
                        override fun onProviderEnabled(provider: String) {}
                        @Deprecated("Legacy Android callback")
                        override fun onStatusChanged(provider: String?, status: Int, extras: Bundle?) {}
                    }
                    listener = current
                    manager.requestLocationUpdates(LocationManager.GPS_PROVIDER, 0L, 0f, current, Looper.getMainLooper())
                    handler.postDelayed(timeout, 15000L)
                } catch (_: Exception) {
                    if (pending != null) finish(null, "unavailable") else result.error("unavailable", "GPS unavailable", null)
                }
            }
            else -> result.notImplemented()
        }
    }
    private fun finish(value: Map<String, Any>?, error: String?) {
        handler.removeCallbacks(timeout)
        val old = listener
        listener = null
        if (old != null) { try { manager.removeUpdates(old) } catch (_: Exception) {} }
        val result = pending
        pending = null
        if (result != null) {
            if (error == null) result.success(value) else result.error(error, "GPS unavailable", null)
        }
    }
}
