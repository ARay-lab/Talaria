package com.talaria.talaria

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.drawable.BitmapDrawable
import android.os.Build
import androidx.core.app.NotificationCompat
import androidx.core.app.Person
import androidx.core.content.ContextCompat

object NotificationHelper {
    const val CONNECTION_NOTIFICATION_ID = 1001
    private const val CHAT_NOTIFICATION_ID = 2001
    private const val FEED_SUMMARY_NOTIFICATION_ID = 2002
    private const val BRAND_COLOR = 0xFF4F5FD5.toInt()
    private const val URGENT_COLOR = 0xFFD93848.toInt()
    private const val GROUP_KEY_CHAT = "com.talaria.notifications.CHAT"
    private const val GROUP_KEY_FEED = "com.talaria.notifications.FEED"
    private const val MAX_CHAT_HISTORY = 6

    private data class ChatEntry(
        val sender: String,
        val text: String,
        val timestampMs: Long,
    )

    private val chatHistory = ArrayDeque<ChatEntry>()
    @Volatile
    private var cachedLargeIcon: Bitmap? = null

    fun clearChatHistory() {
        synchronized(chatHistory) {
            chatHistory.clear()
        }
    }

    private fun largeIcon(context: Context): Bitmap? {
        cachedLargeIcon?.let { return it }
        return try {
            val drawable = context.applicationInfo.loadIcon(context.packageManager)
            val bmp = if (drawable is BitmapDrawable && drawable.bitmap != null) {
                drawable.bitmap
            } else {
                val width = drawable.intrinsicWidth.coerceAtLeast(96)
                val height = drawable.intrinsicHeight.coerceAtLeast(96)
                Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888).also { canvasBmp ->
                    val canvas = Canvas(canvasBmp)
                    drawable.setBounds(0, 0, canvas.width, canvas.height)
                    drawable.draw(canvas)
                }
            }
            cachedLargeIcon = bmp
            bmp
        } catch (_: Exception) {
            null
        }
    }

    fun connectionChannelId(context: Context): String {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return BackgroundPolicy.CHANNEL_CONNECTION
        val manager = context.getSystemService(NotificationManager::class.java)
            ?: return BackgroundPolicy.CHANNEL_CONNECTION
        return BackgroundPolicy.connectionChannelId(
            hasLegacy = manager.getNotificationChannel(BackgroundPolicy.LEGACY_CHANNEL_CONNECTION) != null,
            hasCurrent = manager.getNotificationChannel(BackgroundPolicy.CHANNEL_CONNECTION) != null,
        )
    }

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
            lightColor = URGENT_COLOR
        }
        val proactive = NotificationChannel(
            BackgroundPolicy.CHANNEL_PROACTIVE,
            "助手主动消息",
            NotificationManager.IMPORTANCE_DEFAULT,
        ).apply {
            description = "Hermes 主动发来的消息与任务完成通知"
            enableLights(true)
            lightColor = BRAND_COLOR
        }
        val feed = NotificationChannel(
            BackgroundPolicy.CHANNEL_FEED,
            "动态简报",
            NotificationManager.IMPORTANCE_LOW,
        ).apply {
            description = "定时简报、监控变化与 Feed 新动态（低打扰）"
            setShowBadge(false)
        }
        manager.createNotificationChannels(listOf(urgent, proactive, feed))
    }

    // Only create this channel when the service is about to enter the foreground.
    fun ensureConnectionChannel(context: Context) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager = context.getSystemService(NotificationManager::class.java) ?: return
        val connection = NotificationChannel(
            connectionChannelId(context),
            "后台保活连接（静默）",
            NotificationManager.IMPORTANCE_LOW,
        ).apply {
            description = "保持与自托管 Talaria Server 的 WSS 长连接；静默运行，不影响重要提醒与助手主动消息"
            setShowBadge(false)
            setSound(null, null)
            enableVibration(false)
            enableLights(false)
            lockscreenVisibility = Notification.VISIBILITY_SECRET
        }
        manager.createNotificationChannel(connection)
    }

    fun canOpenConnectionSettings(context: Context): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return false
        val manager = context.getSystemService(NotificationManager::class.java) ?: return false
        val id = connectionChannelId(context)
        val channel = manager.getNotificationChannel(id) ?: return false
        // startForeground can defer posting. Channel existence alone is insufficient.
        return BackgroundPolicy.canOpenConnectionSettings(
            blocked = channel.importance == NotificationManager.IMPORTANCE_NONE,
            foregroundPosted = manager.activeNotifications.any {
                it.id == CONNECTION_NOTIFICATION_ID && it.notification.channelId == id &&
                    (it.notification.flags and Notification.FLAG_FOREGROUND_SERVICE) != 0
            },
        )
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

    @Volatile
    private var lastConnectionStatus: String? = null

    fun resetConnectionStatus() {
        lastConnectionStatus = null
    }

    fun connectionNotification(context: Context, statusText: String): Notification {
        val builder = NotificationCompat.Builder(context, connectionChannelId(context))
            .setSmallIcon(R.drawable.ic_notification_talaria)
            .setColor(BRAND_COLOR)
            .setContentTitle("Talaria")
            .setContentText(statusText)
            .setOngoing(true)
            .setSilent(true)
            .setOnlyAlertOnce(true)
            .setShowWhen(false)
            .setDefaults(0)
            .setVisibility(NotificationCompat.VISIBILITY_SECRET)
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .setCategory(NotificationCompat.CATEGORY_SERVICE)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            builder.setForegroundServiceBehavior(NotificationCompat.FOREGROUND_SERVICE_DEFERRED)
        }
        launchIntent(context)?.let { builder.setContentIntent(it) }
        return builder.build()
    }

    fun updateConnection(context: Context, statusText: String) {
        if (!BackgroundPolicy.shouldUpdateConnectionNotification(lastConnectionStatus, statusText)) {
            return
        }
        val manager = context.getSystemService(NotificationManager::class.java) ?: return
        lastConnectionStatus = statusText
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
        val urgent = channel == BackgroundPolicy.CHANNEL_URGENT
        val assistant = ServicePrefs.assistantName(context)
        val displayTitle = title.ifBlank { assistant }
        val preview = BackgroundPolicy.formatNotificationPreview(body).ifBlank { displayTitle }
        val now = System.currentTimeMillis()
        val icon = largeIcon(context)

        // Merge non-urgent chat messages into one MessagingStyle conversation card so
        // consecutive assistant messages update cleanly instead of spamming the shade.
        if (!feed && !urgent) {
            val entries = synchronized(chatHistory) {
                chatHistory.addLast(ChatEntry(displayTitle, preview, now))
                while (chatHistory.size > MAX_CHAT_HISTORY) {
                    chatHistory.removeFirst()
                }
                chatHistory.toList()
            }
            val me = Person.Builder().setName("我").build()
            val messagingStyle = NotificationCompat.MessagingStyle(me)
            if (entries.size > 1) {
                messagingStyle.setConversationTitle("$assistant · ${entries.size} 条新消息")
            }
            for (entry in entries) {
                val sender = Person.Builder().setName(entry.sender).build()
                messagingStyle.addMessage(entry.text, entry.timestampMs, sender)
            }
            val builder = NotificationCompat.Builder(context, channel)
                .setSmallIcon(R.drawable.ic_notification_talaria)
                .setColor(BRAND_COLOR)
                .setContentTitle(displayTitle)
                .setContentText(preview)
                .setSubText("对话")
                .setStyle(messagingStyle)
                .setGroup(GROUP_KEY_CHAT)
                .setNumber(entries.size)
                .setWhen(now)
                .setShowWhen(true)
                .setAutoCancel(true)
                .setVisibility(NotificationCompat.VISIBILITY_PRIVATE)
                .setCategory(NotificationCompat.CATEGORY_MESSAGE)
                .setPriority(NotificationCompat.PRIORITY_DEFAULT)
            if (icon != null) builder.setLargeIcon(icon)
            launchIntent(context, CHAT_NOTIFICATION_ID, targetId, false)?.let { builder.setContentIntent(it) }
            manager.notify(CHAT_NOTIFICATION_ID, builder.build())
            android.util.Log.d("TalariaBgService", "event=$eventId posted merged chat channel=$channel count=${entries.size}")
            return
        }

        val entity = if (targetId > 0) targetId else eventId
        val notificationId = 10_000 + (entity % 100_000_000).toInt() * 2 + (if (feed) 1 else 0)
        val builder = NotificationCompat.Builder(context, channel)
            .setSmallIcon(R.drawable.ic_notification_talaria)
            .setColor(if (urgent) URGENT_COLOR else BRAND_COLOR)
            .setContentTitle(displayTitle)
            .setContentText(preview)
            .setSubText(if (urgent) "重要提醒" else "动态简报")
            .setStyle(
                NotificationCompat.BigTextStyle()
                    .setBigContentTitle(displayTitle)
                    .bigText(preview)
                    .setSummaryText(if (urgent) assistant else "Talaria 动态")
            )
            .setWhen(now)
            .setShowWhen(true)
            .setAutoCancel(true)
            .setOnlyAlertOnce(true)
            .setVisibility(NotificationCompat.VISIBILITY_PRIVATE)
            .setCategory(if (urgent) NotificationCompat.CATEGORY_ALARM else NotificationCompat.CATEGORY_RECOMMENDATION)
            .setPriority(if (urgent) NotificationCompat.PRIORITY_HIGH else NotificationCompat.PRIORITY_LOW)
        if (icon != null) builder.setLargeIcon(icon)
        if (feed) builder.setGroup(GROUP_KEY_FEED)
        launchIntent(context, notificationId, targetId, feed)?.let { builder.setContentIntent(it) }
        manager.notify(notificationId, builder.build())

        if (feed) {
            val summary = NotificationCompat.Builder(context, channel)
                .setSmallIcon(R.drawable.ic_notification_talaria)
                .setColor(BRAND_COLOR)
                .setContentTitle("Talaria 动态简报")
                .setContentText(displayTitle)
                .setGroup(GROUP_KEY_FEED)
                .setGroupSummary(true)
                .setAutoCancel(true)
                .setSilent(true)
                .setPriority(NotificationCompat.PRIORITY_LOW)
            launchIntent(context, FEED_SUMMARY_NOTIFICATION_ID, targetId, true)?.let { summary.setContentIntent(it) }
            manager.notify(FEED_SUMMARY_NOTIFICATION_ID, summary.build())
        }
        android.util.Log.d("TalariaBgService", "event=$eventId posted channel=$channel id=$notificationId")
    }
}
