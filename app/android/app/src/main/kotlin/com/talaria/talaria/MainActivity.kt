package com.talaria.talaria

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.Settings
import android.widget.Toast
import androidx.core.app.ActivityCompat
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

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        NotificationHelper.ensureChannels(this)
    }

    override fun onResume() {
        super.onResume()
        ServicePrefs.setAppForeground(true)
    }

    override fun onPause() {
        ServicePrefs.setAppForeground(false)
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
                        ServicePrefs.saveConfig(this, baseUrl, token, assistantName)
                        val initialCursor = call.argument<Number>("initialCursor")?.toLong()
                        if (initialCursor != null) ServicePrefs.setBootstrap(this, baseUrl, initialCursor)
                        if (ServicePrefs.isConfigured(this) && ServicePrefs.isEnabled(this)) {
                            BackgroundConnectionService.start(this)
                        } else if (!ServicePrefs.isConfigured(this)) {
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
                    "requestNotificationPermission" -> result.success(requestNotificationPermission())
                    "requestBatteryOptimization" -> result.success(requestIgnoreBatteryOptimizations())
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
        if (handleIncomingShare(intent) != null) {
            // Consume the launch share exactly once; Flutter reads it from the
            // persisted inbox on startup and shows the destination sheet.
            setIntent(Intent(Intent.ACTION_MAIN))
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        if (captureNotification(intent)) {
            channel?.invokeMethod("notificationOpened", null)
            return
        }
        val share = handleIncomingShare(intent)
        if (share != null) {
            setIntent(Intent(Intent.ACTION_MAIN))
            channel?.invokeMethod("onShareReceived", share)
        } else {
            setIntent(intent)
        }
    }

    private fun handleIncomingShare(intent: Intent?): Map<String, Any>? {
        val share = ShareInbox.handleShareIntent(this, intent)
        val isShareAction = intent?.action == Intent.ACTION_SEND || intent?.action == Intent.ACTION_SEND_MULTIPLE
        if (share == null && isShareAction) {
            Toast.makeText(
                this,
                "无法读取分享内容（文件可能超过 25 MB 或不可访问）",
                Toast.LENGTH_LONG,
            ).show()
        }
        return share
    }

    private fun requestNotificationPermission(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return true
        if (ContextCompat.checkSelfPermission(this, Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED) {
            return true
        }
        ActivityCompat.requestPermissions(
            this,
            arrayOf(Manifest.permission.POST_NOTIFICATIONS),
            REQUEST_NOTIFICATION_PERMISSION,
        )
        return false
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
        private const val CHANNEL = "talaria.native"
        private const val REQUEST_NOTIFICATION_PERMISSION = 9001
    }
}
