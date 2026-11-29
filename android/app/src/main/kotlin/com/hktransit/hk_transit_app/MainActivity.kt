package com.hktransit.hk_transit_app

import android.Manifest
import android.annotation.SuppressLint
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.location.Location
import android.location.LocationListener
import android.location.LocationManager
import android.net.ConnectivityManager
import android.os.BatteryManager
import android.os.PowerManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.CancellationSignal
import android.os.Handler
import android.os.Looper
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private val channelName = "com.hktransit.hk_transit_app/location"
    private val locationPermissionCode = 9001
    private var pendingResult: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "getCurrentLocation" -> {
                        if (pendingResult != null) {
                            result.error("BUSY", "正在定位中，請稍候", null)
                            return@setMethodCallHandler
                        }
                        pendingResult = result
                        requestLocationWithPermission()
                    }
                    "openUrl" -> {
                        val url = call.argument<String>("url")
                        if (url.isNullOrBlank()) {
                            result.error("INVALID_URL", "無效網址", null)
                        } else {
                            try {
                                val intent = Intent(Intent.ACTION_VIEW, Uri.parse(url))
                                startActivity(intent)
                                result.success(true)
                            } catch (e: Exception) {
                                result.error("OPEN_FAILED", e.message, null)
                            }
                        }
                    }
                    // 遷移期，下一版本移除 (Legacy SharedPreferences bridge for AppPrefs migration)
                    "getPref" -> {
                        val key = call.argument<String>("key")
                        if (key.isNullOrBlank()) {
                            result.success(null)
                        } else {
                            val prefs = getSharedPreferences("hk_transit_prefs", Context.MODE_PRIVATE)
                            result.success(prefs.getString(key, null))
                        }
                    }
                    // 遷移期，下一版本移除 (Legacy SharedPreferences bridge for AppPrefs migration)
                    "setPref" -> {
                        val key = call.argument<String>("key")
                        val value = call.argument<String>("value")
                        if (key.isNullOrBlank()) {
                            result.success(false)
                        } else {
                            val prefs = getSharedPreferences("hk_transit_prefs", Context.MODE_PRIVATE)
                            prefs.edit().putString(key, value).apply()
                            result.success(true)
                        }
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private fun requestLocationWithPermission() {
        val fine = ContextCompat.checkSelfPermission(
            this,
            Manifest.permission.ACCESS_FINE_LOCATION
        ) == PackageManager.PERMISSION_GRANTED
        val coarse = ContextCompat.checkSelfPermission(
            this,
            Manifest.permission.ACCESS_COARSE_LOCATION
        ) == PackageManager.PERMISSION_GRANTED

        if (fine || coarse) {
            fetchCurrentLocation(hasFine = fine)
        } else {
            ActivityCompat.requestPermissions(
                this,
                arrayOf(
                    Manifest.permission.ACCESS_FINE_LOCATION,
                    Manifest.permission.ACCESS_COARSE_LOCATION
                ),
                locationPermissionCode
            )
        }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == locationPermissionCode) {
            val fine = ContextCompat.checkSelfPermission(
                this,
                Manifest.permission.ACCESS_FINE_LOCATION
            ) == PackageManager.PERMISSION_GRANTED
            val coarse = ContextCompat.checkSelfPermission(
                this,
                Manifest.permission.ACCESS_COARSE_LOCATION
            ) == PackageManager.PERMISSION_GRANTED
            if (fine || coarse) {
                fetchCurrentLocation(hasFine = fine)
            } else {
                finishError("PERMISSION_DENIED", "請在手機設定允許定位權限以自動偵測起點")
            }
        }
    }

    @SuppressLint("MissingPermission")
    private fun fetchCurrentLocation(hasFine: Boolean) {
        val lm = getSystemService(Context.LOCATION_SERVICE) as LocationManager
        val gpsEnabled = hasFine && try {
            lm.isProviderEnabled(LocationManager.GPS_PROVIDER)
        } catch (_: Exception) {
            false
        }
        val netEnabled = try {
            lm.isProviderEnabled(LocationManager.NETWORK_PROVIDER)
        } catch (_: Exception) {
            false
        }
        val fusedAvailable = Build.VERSION.SDK_INT >= Build.VERSION_CODES.S && try {
            lm.allProviders.contains(LocationManager.FUSED_PROVIDER) &&
                lm.isProviderEnabled(LocationManager.FUSED_PROVIDER)
        } catch (_: Exception) {
            false
        }

        // Relax freshness / accuracy thresholds when only coarse permission is granted
        // (Android 12+ coarse fixes legitimately report ~1,000-3,000m accuracy).
        val freshMaxAcc = if (hasFine) 150f else 3000f
        val fallbackMaxAcc = if (hasFine) 500f else 5000f
        val fallbackMaxAgeMs = if (hasFine) 900_000L else 3_600_000L

        // Check for a fresh last known location first
        val bestLast = getBestLastKnownLocation(
            lm = lm,
            hasFine = hasFine,
            maxAgeMs = fallbackMaxAgeMs,
            maxAccuracyMeters = fallbackMaxAcc
        )
        if (bestLast != null) {
            val ageMs = System.currentTimeMillis() - bestLast.time
            if (ageMs in 0..90_000 && (!bestLast.hasAccuracy() || bestLast.accuracy <= freshMaxAcc)) {
                finishLocation(bestLast, isCoarse = !hasFine)
                return
            }
        }

        if (!gpsEnabled && !netEnabled && !fusedAvailable) {
            // Even when active providers are off, return a valid cached location if available.
            if (bestLast != null) {
                finishLocation(bestLast, isCoarse = !hasFine)
            } else {
                finishError("GPS_DISABLED", "手機定位服務未開啟，請先開啟定位服務")
            }
            return
        }

        val provider = if (!hasFine) {
            when {
                fusedAvailable -> LocationManager.FUSED_PROVIDER
                netEnabled -> LocationManager.NETWORK_PROVIDER
                else -> LocationManager.PASSIVE_PROVIDER
            }
        } else {
            when {
                netEnabled && !gpsEnabled -> LocationManager.NETWORK_PROVIDER
                fusedAvailable -> LocationManager.FUSED_PROVIDER
                gpsEnabled -> LocationManager.GPS_PROVIDER
                else -> LocationManager.NETWORK_PROVIDER
            }
        }

        val handler = Handler(Looper.getMainLooper())
        var completed = false

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            val cancelSignal = CancellationSignal()
            handler.postDelayed({
                if (!completed) {
                    completed = true
                    cancelSignal.cancel()
                    val fallback = getBestLastKnownLocation(
                        lm = lm,
                        hasFine = hasFine,
                        maxAgeMs = fallbackMaxAgeMs,
                        maxAccuracyMeters = fallbackMaxAcc
                    )
                    if (fallback != null) {
                        finishLocation(fallback, isCoarse = !hasFine)
                    } else {
                        finishError("TIMEOUT", "定位逾時（室內訊號較弱），請到室外重試或手動搜尋車站")
                    }
                }
            }, 9000)

            try {
                lm.getCurrentLocation(provider, cancelSignal, mainExecutor) { loc ->
                    if (!completed) {
                        completed = true
                        handler.removeCallbacksAndMessages(null)
                        if (loc != null) {
                            finishLocation(loc, isCoarse = !hasFine)
                        } else {
                            val fallback = getBestLastKnownLocation(
                                lm = lm,
                                hasFine = hasFine,
                                maxAgeMs = fallbackMaxAgeMs,
                                maxAccuracyMeters = fallbackMaxAcc
                            )
                            if (fallback != null) {
                                finishLocation(fallback, isCoarse = !hasFine)
                            } else {
                                finishError("NO_FIX", "暫時未能取得位置，請稍後重試")
                            }
                        }
                    }
                }
            } catch (e: Exception) {
                if (!completed) {
                    completed = true
                    handler.removeCallbacksAndMessages(null)
                    val fallback = getBestLastKnownLocation(
                        lm = lm,
                        hasFine = hasFine,
                        maxAgeMs = fallbackMaxAgeMs,
                        maxAccuracyMeters = fallbackMaxAcc
                    )
                    if (fallback != null) finishLocation(fallback, isCoarse = !hasFine)
                    else finishError("ERROR", "定位發生錯誤：${e.message}")
                }
            }
        } else {
            val listener = object : LocationListener {
                override fun onLocationChanged(location: Location) {
                    if (!completed) {
                        completed = true
                        handler.removeCallbacksAndMessages(null)
                        lm.removeUpdates(this)
                        finishLocation(location, isCoarse = !hasFine)
                    }
                }
                override fun onProviderDisabled(p: String) {}
                override fun onProviderEnabled(p: String) {}
                @Deprecated("Deprecated in Android API")
                override fun onStatusChanged(p: String?, status: Int, extras: Bundle?) {}
            }

            handler.postDelayed({
                if (!completed) {
                    completed = true
                    lm.removeUpdates(listener)
                    val fallback = getBestLastKnownLocation(
                        lm = lm,
                        hasFine = hasFine,
                        maxAgeMs = fallbackMaxAgeMs,
                        maxAccuracyMeters = fallbackMaxAcc
                    )
                    if (fallback != null) {
                        finishLocation(fallback, isCoarse = !hasFine)
                    } else {
                        finishError("TIMEOUT", "定位逾時，請稍後重試")
                    }
                }
            }, 9000)

            try {
                var requested = false
                if (hasFine && gpsEnabled) {
                    lm.requestLocationUpdates(LocationManager.GPS_PROVIDER, 0L, 0f, listener, Looper.getMainLooper())
                    requested = true
                }
                if (netEnabled) {
                    lm.requestLocationUpdates(LocationManager.NETWORK_PROVIDER, 0L, 0f, listener, Looper.getMainLooper())
                    requested = true
                }
                if (!requested) {
                    completed = true
                    handler.removeCallbacksAndMessages(null)
                    if (bestLast != null) finishLocation(bestLast, isCoarse = !hasFine)
                    else finishError("NO_FIX", "暫時未能取得大概位置，請稍後重試")
                }
            } catch (e: Exception) {
                if (!completed) {
                    completed = true
                    handler.removeCallbacksAndMessages(null)
                    val fallback = getBestLastKnownLocation(
                        lm = lm,
                        hasFine = hasFine,
                        maxAgeMs = fallbackMaxAgeMs,
                        maxAccuracyMeters = fallbackMaxAcc
                    )
                    if (fallback != null) finishLocation(fallback, isCoarse = !hasFine)
                    else finishError("ERROR", "定位發生錯誤：${e.message}")
                }
            }
        }
    }

    @SuppressLint("MissingPermission")
    private fun getBestLastKnownLocation(
        lm: LocationManager,
        hasFine: Boolean = true,
        maxAgeMs: Long = 900_000L,
        maxAccuracyMeters: Float = 500f
    ): Location? {
        val now = System.currentTimeMillis()
        val providers = buildList {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S &&
                lm.allProviders.contains(LocationManager.FUSED_PROVIDER)
            ) {
                add(LocationManager.FUSED_PROVIDER)
            }
            if (hasFine) {
                add(LocationManager.GPS_PROVIDER)
            }
            add(LocationManager.NETWORK_PROVIDER)
            add(LocationManager.PASSIVE_PROVIDER)
        }
        var best: Location? = null
        for (p in providers) {
            val loc = try {
                lm.getLastKnownLocation(p)
            } catch (_: Exception) {
                null
            } ?: continue
            val ageMs = now - loc.time
            if (ageMs < 0L || ageMs > maxAgeMs) continue
            if (loc.hasAccuracy() && loc.accuracy > maxAccuracyMeters) continue
            if (best == null || loc.time > best.time) {
                best = loc
            }
        }
        return best
    }

    private fun finishLocation(loc: Location, isCoarse: Boolean = false) {
        val res = pendingResult
        pendingResult = null
        val approximate = isCoarse ||
            (loc.provider != LocationManager.GPS_PROVIDER && loc.hasAccuracy() && loc.accuracy > 500f)
        res?.success(
            mapOf(
                "lat" to loc.latitude,
                "lng" to loc.longitude,
                "accuracy" to loc.accuracy.toDouble(),
                "isCoarse" to approximate
            )
        )
    }

    private fun finishError(code: String, message: String) {
        val res = pendingResult
        pendingResult = null
        res?.error(code, message, null)
    }
}
