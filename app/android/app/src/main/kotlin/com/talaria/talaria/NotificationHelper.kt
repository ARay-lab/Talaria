package com.talaria.talaria

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat

object NotificationHelper {
    const val CONNECTION_NOTIFICATION_ID = 1001

    fun ensureChannels(context: Context) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager = context.getSystemService(NotificationManager::class.java) ?: return

        val urgent = NotificationChannel(
            BackgroundPolicy.CHANNEL_URGENT,
            "重要提醒",
            NotificationManager.IMPORTANCE_HIGH,
        ).apply {
            description = "需要立刻处理的重要提醒、紧急告警"
            enableVibration(true)
            enableLights(true)
        }
        val proactive = NotificationChannel(
            BackgroundPolicy.CHANNEL_PROACTIVE,
            "助手主动消息",
            NotificationManager.IMPORTANCE_DEFAULT,
        ).apply {
            description = "Hermes 主动发来的消息与任务完成通知"
        }
        val feed = NotificationChannel(
            BackgroundPolicy.CHANNEL_FEED,
            "动态简报",
            NotificationManager.IMPORTANCE_LOW,
        ).apply {
            description = "定时简报、监控变化与 Feed 新动态（低打扰）"
            setShowBadge(false)
        }
        val connection = NotificationChannel(
            BackgroundPolicy.CHANNEL_CONNECTION,
            "后台保活连接",
            NotificationManager.IMPORTANCE_LOW,
        ).apply {
            description = "保持与自托管 Talaria Server 的 WSS 长连接"
            setShowBadge(false)
            setSound(null, null)
        }
        manager.createNotificationChannels(listOf(urgent, proactive, feed, connection))
    }

    private fun launchIntent(context: Context, code: Int = 0, target: Long = 0, feed: Boolean = false): PendingIntent? {
        val intent = context.packageManager.getLaunchIntentForPackage(context.packageName)?.apply {
            putExtra("talariaTargetId", target)
            putExtra("talariaFeed", feed)
            addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP)
        } ?: return null
        val flags = PendingIntent.FLAG_UPDATE_CURRENT or
            (if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) PendingIntent.FLAG_IMMUTABLE else 0)
        return PendingIntent.getActivity(context, code, intent, flags)
    }

    fun connectionNotification(context: Context, statusText: String): Notification {
        val builder = NotificationCompat.Builder(context, BackgroundPolicy.CHANNEL_CONNECTION)
            .setSmallIcon(R.drawable.ic_notification_talaria)
            .setContentTitle("Talaria 后台连接")
            .setContentText(statusText)
            .setOngoing(true)
            .setSilent(true)
            .setVisibility(NotificationCompat.VISIBILITY_SECRET)
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .setCategory(NotificationCompat.CATEGORY_SERVICE)
        launchIntent(context)?.let { builder.setContentIntent(it) }
        return builder.build()
    }

    fun updateConnection(context: Context, statusText: String) {
        val manager = context.getSystemService(NotificationManager::class.java) ?: return
        manager.notify(CONNECTION_NOTIFICATION_ID, connectionNotification(context, statusText))
    }

    fun showEventNotification(
        context: Context,
        eventId: Long,
        targetId: Long,
        type: String,
        level: String,
        title: String,
        body: String,
    ) {
        val channel = BackgroundPolicy.channelFor(type, level) ?: return
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
            ContextCompat.checkSelfPermission(context, Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
        ) {
            return
        }
        val manager = context.getSystemService(NotificationManager::class.java) ?: return
        ensureChannels(context)

        val feed = type.startsWith("feed.")
        val entity = if (targetId > 0) targetId else eventId
        val notificationId = 2000 + (entity % 100000000).toInt() * 2 + (if (feed) 1 else 0)
        val builder = NotificationCompat.Builder(context, channel)
            .setSmallIcon(R.drawable.ic_notification_talaria)
            .setContentTitle(title.ifBlank { ServicePrefs.assistantName(context) })
            .setContentText(body)
            .setStyle(NotificationCompat.BigTextStyle().bigText(body))
            .setAutoCancel(true)
            .setOnlyAlertOnce(true)
            .setVisibility(NotificationCompat.VISIBILITY_PRIVATE)
            .setCategory(if (channel == BackgroundPolicy.CHANNEL_URGENT) NotificationCompat.CATEGORY_ALARM else NotificationCompat.CATEGORY_MESSAGE)
            .setPriority(
                when (channel) {
                    BackgroundPolicy.CHANNEL_URGENT -> NotificationCompat.PRIORITY_HIGH
                    BackgroundPolicy.CHANNEL_PROACTIVE -> NotificationCompat.PRIORITY_DEFAULT
                    else -> NotificationCompat.PRIORITY_LOW
                }
            )
        launchIntent(context, notificationId, targetId, feed)?.let { builder.setContentIntent(it) }
        manager.notify(notificationId, builder.build())
        android.util.Log.d("TalariaBgService", "event=$eventId posted channel=$channel id=$notificationId")
    }
}
