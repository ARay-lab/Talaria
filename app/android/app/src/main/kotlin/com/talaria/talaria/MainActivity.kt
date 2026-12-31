package com.talaria.talaria

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.PowerManager
import android.provider.Settings
import android.widget.Toast
import androidx.core.app.ActivityCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var notificationTarget: Map<String, Any>? = null

    private fun captureNotification(intent: Intent?): Boolean {
        val id = intent?.getLongExtra("talariaTargetId", 0L) ?: return false
        if (id <= 0) return false
        notificationTarget = mapOf("id" to id, "feed" to intent.getBooleanExtra("talariaFeed", false))
        intent.removeExtra("talariaTargetId")
        return true
    }

    private var channel: MethodChannel? = null
    private var pendingNotificationPermissionResult: MethodChannel.Result? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        NotificationHelper.ensureChannels(this)
    }

    override fun onResume() {
        super.onResume()
        ServicePrefs.setAppForeground(true)
        NotificationHelper.clearDeliveredNotifications(this)
    }

    override fun onPause() {
        ServicePrefs.setAppForeground(false)
        BackgroundConnectionService.probe(this)
        super.onPause()
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val methodChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
        channel = methodChannel
        methodChannel.setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "takeNotification" -> {
                        result.success(notificationTarget)
                        notificationTarget = null
                    }
                    "notificationMode" -> {
                        ServicePrefs.setNotificationMode(this, call.arguments as String)
                        result.success(null)
                    }
                    "syncConfig" -> {
                        val baseUrl = call.argument<String>("baseUrl")?.trim().orEmpty()
                        val token = call.argument<String>("token")?.trim().orEmpty()
                        val assistantName = call.argument<String>("assistantName")
                        val assistantAvatarUrl = call.argument<String>("assistantAvatarUrl")
                        ServicePrefs.saveConfig(this, baseUrl, token, assistantName, assistantAvatarUrl)
                        NotificationHelper.refreshAvatarAsync(this)
                        val initialCursor = call.argument<Number>("initialCursor")?.toLong()
                        if (initialCursor != null) ServicePrefs.setBootstrap(this, baseUrl, initialCursor)
                        ServicePrefs.setEnabled(this, true)
                        if (ServicePrefs.isConfigured(this)) {
                            BackgroundConnectionService.start(this)
                        } else {
                            BackgroundConnectionService.stop(this)
                        }
                        result.success(null)
                    }
                    "startService" -> {
                        ServicePrefs.setEnabled(this, true)
                        if (ServicePrefs.isConfigured(this)) BackgroundConnectionService.start(this)
                        result.success(ServicePrefs.isConfigured(this))
                    }
                    "stopService" -> {
                        ServicePrefs.setEnabled(this, false)
                        BackgroundConnectionService.stop(this)
                        result.success(true)
                    }
                    "serviceStatus" -> {
                        val status = when {
                            BackgroundConnectionService.isRunning -> "running"
                            !ServicePrefs.isConfigured(this) -> "unavailable"
                            !ServicePrefs.isEnabled(this) -> "stopped"
                            else -> "stopped"
                        }
                        result.success(status)
                    }
                    "requestNotificationPermission" -> requestNotificationPermission(result)
                    "isNotificationPermissionGranted" -> result.success(isNotificationPermissionGranted())
                    "requestBatteryOptimization" -> result.success(requestIgnoreBatteryOptimizations())
                    "isBatteryOptimizationIgnored" -> result.success(isBatteryOptimizationIgnored())
                    "canOpenConnectionSettings" -> result.success(NotificationHelper.canOpenConnectionSettings(this))
                    "openConnectionNotificationSettings" -> result.success(openConnectionNotificationSettings())
                    "getPendingShare" -> result.success(ShareInbox.pending(this))
                    "consumePendingShare" -> {
                        ShareInbox.consume(this)
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            } catch (e: Exception) {
                result.error("TALARIA_NATIVE_ERROR", e.message, null)
            }
        }
        captureNotification(intent)
        handleIncomingShare(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        if (captureNotification(intent)) {
            channel?.invokeMethod("notificationOpened", null)
            return
        }
        if (!handleIncomingShare(intent)) setIntent(intent)
    }

    private fun handleIncomingShare(intent: Intent?): Boolean {
        if (intent?.action != Intent.ACTION_SEND && intent?.action != Intent.ACTION_SEND_MULTIPLE) return false
        setIntent(Intent(Intent.ACTION_MAIN))
        // Copy content URIs while the temporary grant is active, off the main thread.
        shareWorker.execute {
            val share = runCatching { ShareInbox.handleShareIntent(applicationContext, intent) }.getOrNull()
            runOnUiThread {
                if (isDestroyed || isFinishing) return@runOnUiThread
                if (share != null) {
                    channel?.invokeMethod("onShareReceived", share)
                } else {
                    Toast.makeText(this,
                        "无法读取分享内容（最多 20 个文件，单个 100 MB，合计 200 MB，请检查大小和读取权限）",
                        Toast.LENGTH_LONG).show()
                }
            }
        }
        return true
    }

    private fun isNotificationPermissionGranted(): Boolean {
        val enabled = NotificationManagerCompat.from(this).areNotificationsEnabled()
        if (!enabled) return false
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return true
        return ContextCompat.checkSelfPermission(
            this,
            Manifest.permission.POST_NOTIFICATIONS,
        ) == PackageManager.PERMISSION_GRANTED
    }

    private fun isBatteryOptimizationIgnored(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) return true
        val pm = getSystemService(PowerManager::class.java) ?: return false
        return pm.isIgnoringBatteryOptimizations(packageName)
    }

    private fun openNotificationSettings() {
        try {
            val intent = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).apply {
                    putExtra(Settings.EXTRA_APP_PACKAGE, packageName)
                }
            } else {
                Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:$packageName"))
            }
            startActivity(intent)
        } catch (_: Exception) {
        }
    }

    private fun openConnectionNotificationSettings(): Boolean {
        if (!NotificationHelper.canOpenConnectionSettings(this)) return false
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            try {
                val intent = Intent(Settings.ACTION_CHANNEL_NOTIFICATION_SETTINGS).apply {
                    putExtra(Settings.EXTRA_APP_PACKAGE, packageName)
                    putExtra(Settings.EXTRA_CHANNEL_ID, NotificationHelper.connectionChannelId(this@MainActivity))
                }
                startActivity(intent)
                return true
            } catch (_: Exception) {
                return false
            }
        }
        return false
    }

    private fun requestNotificationPermission(result: MethodChannel.Result) {
        if (isNotificationPermissionGranted()) {
            result.success(true)
            return
        }
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) {
            openNotificationSettings()
            result.success(false)
            return
        }
        pendingNotificationPermissionResult?.success(false)
        pendingNotificationPermissionResult = result
        ActivityCompat.requestPermissions(
            this,
            arrayOf(Manifest.permission.POST_NOTIFICATIONS),
            REQUEST_NOTIFICATION_PERMISSION,
        )
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == REQUEST_NOTIFICATION_PERMISSION) {
            val pending = pendingNotificationPermissionResult
            pendingNotificationPermissionResult = null
            pending?.success(isNotificationPermissionGranted())
        }
    }

    private fun requestIgnoreBatteryOptimizations(): Boolean {
        return try {
            val direct = Intent(
                Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS,
                Uri.parse("package:$packageName"),
            )
            startActivity(direct)
            true
        } catch (_: Exception) {
            try {
                startActivity(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS))
            } catch (_: Exception) {
            }
            false
        }
    }

    companion object {
        private val shareWorker = java.util.concurrent.Executors.newSingleThreadExecutor()
        private const val CHANNEL = "talaria.native"
        private const val REQUEST_NOTIFICATION_PERMISSION = 9001
    }
}
