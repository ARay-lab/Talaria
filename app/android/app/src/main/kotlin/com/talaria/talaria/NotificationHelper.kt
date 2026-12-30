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
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.PorterDuff
import android.graphics.PorterDuffXfermode
import android.graphics.Rect
import android.os.Build
import androidx.core.app.NotificationCompat
import androidx.core.app.Person
import androidx.core.content.ContextCompat
import androidx.core.graphics.drawable.IconCompat
import okhttp3.OkHttpClient
import okhttp3.Request
import java.io.File
import java.io.FileOutputStream
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

object NotificationHelper {
    const val CONNECTION_NOTIFICATION_ID = 1001
    private const val CHAT_NOTIFICATION_ID = 2001
    private const val BRAND_COLOR = 0xFF4F5FD5.toInt()
    private const val URGENT_COLOR = 0xFFD93848.toInt()
    private const val GROUP_KEY_CHAT = "com.talaria.notifications.CHAT"
    private const val MAX_CHAT_HISTORY = 6
    private const val AVATAR_TARGET_PX = 192
    private const val AVATAR_CACHE_FILE = "assistant_avatar_circle.png"
    private const val AVATAR_URL_FILE = "assistant_avatar_url.txt"

    private data class ChatEntry(
        val sender: String,
        val text: String,
        val timestampMs: Long,
    )

    private val chatHistory = ArrayDeque<ChatEntry>()
    private val avatarLock = Any()
    private val avatarExecutor = Executors.newSingleThreadExecutor()
    private val avatarHttpClient = OkHttpClient.Builder()
        .connectTimeout(8, TimeUnit.SECONDS)
        .readTimeout(10, TimeUnit.SECONDS)
        .build()

    @Volatile
    private var cachedAvatarUrl: String? = null

    @Volatile
    private var cachedAvatarBitmap: Bitmap? = null

    @Volatile
    private var inFlightAvatarUrl: String? = null

    fun clearChatHistory() {
        synchronized(chatHistory) {
            chatHistory.clear()
        }
    }

    /**
     * Cancels all delivered notifications except the persistent foreground
     * keep-alive service notification ([CONNECTION_NOTIFICATION_ID]) and clears
     * stacked unread chat history.
     */
    fun clearDeliveredNotifications(context: Context) {
        clearChatHistory()
        val manager = context.getSystemService(NotificationManager::class.java) ?: return
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            try {
                for (sbn in manager.activeNotifications) {
                    if (sbn.id != CONNECTION_NOTIFICATION_ID) {
                        manager.cancel(sbn.tag, sbn.id)
                    }
                }
                return
            } catch (_: Exception) {
            }
        }
        manager.cancel(CHAT_NOTIFICATION_ID)
    }

    fun refreshAvatarAsync(context: Context) {
        val appContext = context.applicationContext
        val baseUrl = ServicePrefs.baseUrl(appContext)
        val rawAvatar = ServicePrefs.assistantAvatarUrl(appContext)
        val resolvedUrl = BackgroundPolicy.resolveAvatarUrl(baseUrl, rawAvatar)

        if (resolvedUrl == null) {
            synchronized(avatarLock) {
                cachedAvatarUrl = null
                cachedAvatarBitmap = null
                inFlightAvatarUrl = null
            }
            avatarExecutor.execute { clearDiskAvatarCache(appContext) }
            return
        }

        synchronized(avatarLock) {
            if (cachedAvatarUrl == resolvedUrl && cachedAvatarBitmap != null) return
            if (inFlightAvatarUrl == resolvedUrl) return
            inFlightAvatarUrl = resolvedUrl
        }

        val token = ServicePrefs.token(appContext)
        avatarExecutor.execute {
            try {
                val diskBitmap = readDiskAvatarCache(appContext, resolvedUrl)
                if (diskBitmap != null) {
                    synchronized(avatarLock) {
                        if (inFlightAvatarUrl == resolvedUrl) {
                            cachedAvatarUrl = resolvedUrl
                            cachedAvatarBitmap = diskBitmap
                            inFlightAvatarUrl = null
                        }
                    }
                    return@execute
                }

                val requestBuilder = Request.Builder().url(resolvedUrl)
                if (token.isNotEmpty() && BackgroundPolicy.shouldAttachBearerToken(baseUrl, resolvedUrl)) {
                    requestBuilder.header("Authorization", "Bearer $token")
                }
                avatarHttpClient.newCall(requestBuilder.build()).execute().use { response ->
                    if (!response.isSuccessful) return@use
                    val bytes = response.body?.bytes() ?: return@use
                    val decoded = BitmapFactory.decodeByteArray(bytes, 0, bytes.size) ?: return@use
                    val circular = createCircularBitmap(decoded, AVATAR_TARGET_PX)
                    if (circular !== decoded) decoded.recycle()
                    writeDiskAvatarCache(appContext, resolvedUrl, circular)
                    synchronized(avatarLock) {
                        if (inFlightAvatarUrl == resolvedUrl) {
                            cachedAvatarUrl = resolvedUrl
                            cachedAvatarBitmap = circular
                        }
                    }
                }
            } catch (_: Exception) {
            } finally {
                synchronized(avatarLock) {
                    if (inFlightAvatarUrl == resolvedUrl) {
                        inFlightAvatarUrl = null
                    }
                }
            }
        }
    }

    private fun customAvatarBitmap(context: Context): Bitmap? {
        val appContext = context.applicationContext
        val resolvedUrl = BackgroundPolicy.resolveAvatarUrl(
            ServicePrefs.baseUrl(appContext),
            ServicePrefs.assistantAvatarUrl(appContext),
        ) ?: return null

        synchronized(avatarLock) {
            if (cachedAvatarUrl == resolvedUrl && cachedAvatarBitmap != null) {
                return cachedAvatarBitmap
            }
        }

        val fromDisk = readDiskAvatarCache(appContext, resolvedUrl)
        if (fromDisk != null) {
            synchronized(avatarLock) {
                cachedAvatarUrl = resolvedUrl
                cachedAvatarBitmap = fromDisk
            }
            return fromDisk
        }

        refreshAvatarAsync(appContext)
        return null
    }

    private fun createCircularBitmap(source: Bitmap, targetPx: Int): Bitmap {
        val minSide = minOf(source.width, source.height).coerceAtLeast(1)
        val outSize = minSide.coerceAtMost(targetPx).coerceAtLeast(1)
        val output = Bitmap.createBitmap(outSize, outSize, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(output)
        val paint = Paint(Paint.ANTI_ALIAS_FLAG)
        val radius = outSize / 2f
        canvas.drawCircle(radius, radius, radius, paint)
        paint.xfermode = PorterDuffXfermode(PorterDuff.Mode.SRC_IN)
        val left = (source.width - minSide) / 2
        val top = (source.height - minSide) / 2
        val srcRect = Rect(left, top, left + minSide, top + minSide)
        val dstRect = Rect(0, 0, outSize, outSize)
        canvas.drawBitmap(source, srcRect, dstRect, paint)
        return output
    }

    private fun readDiskAvatarCache(context: Context, expectedUrl: String): Bitmap? {
        return try {
            val urlFile = File(context.cacheDir, AVATAR_URL_FILE)
            val pngFile = File(context.cacheDir, AVATAR_CACHE_FILE)
            if (!urlFile.exists() || !pngFile.exists()) return null
            if (urlFile.readText().trim() != expectedUrl) return null
            BitmapFactory.decodeFile(pngFile.absolutePath)
        } catch (_: Exception) {
            null
        }
    }

    private fun writeDiskAvatarCache(context: Context, url: String, bitmap: Bitmap) {
        try {
            val pngFile = File(context.cacheDir, AVATAR_CACHE_FILE)
            val urlFile = File(context.cacheDir, AVATAR_URL_FILE)
            FileOutputStream(pngFile).use { out ->
                bitmap.compress(Bitmap.CompressFormat.PNG, 100, out)
            }
            urlFile.writeText(url)
        } catch (_: Exception) {
        }
    }

    private fun clearDiskAvatarCache(context: Context) {
        try {
            File(context.cacheDir, AVATAR_CACHE_FILE).delete()
            File(context.cacheDir, AVATAR_URL_FILE).delete()
        } catch (_: Exception) {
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
            description = "需要立即处理的紧急提醒与告警"
            enableVibration(true)
            enableLights(true)
            lightColor = URGENT_COLOR
        }
        val proactive = NotificationChannel(
            BackgroundPolicy.CHANNEL_PROACTIVE,
            "新消息",
            NotificationManager.IMPORTANCE_DEFAULT,
        ).apply {
            description = "收到新回复或助手发来的消息时提醒"
            enableLights(true)
            lightColor = BRAND_COLOR
        }
        manager.createNotificationChannels(listOf(urgent, proactive))
        // Clean up the deprecated feed briefing channel on existing installs.
        manager.deleteNotificationChannel(BackgroundPolicy.CHANNEL_FEED)
    }

    // Only create this channel when the service is about to enter the foreground.
    fun ensureConnectionChannel(context: Context) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager = context.getSystemService(NotificationManager::class.java) ?: return
        val connection = NotificationChannel(
            connectionChannelId(context),
            "后台运行",
            NotificationManager.IMPORTANCE_LOW,
        ).apply {
            description = "保持消息实时接收，可在系统设置中隐藏"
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
            .setContentTitle("Talaria 后台运行中")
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
        approvalTag: String?,
        approvalDeadlineMs: Long?,
    ) {
        val channel = BackgroundPolicy.channelFor(type, level) ?: return
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
            ContextCompat.checkSelfPermission(context, Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
        ) {
            return
        }
        val manager = context.getSystemService(NotificationManager::class.java) ?: return
        ensureChannels(context)

        val urgent = channel == BackgroundPolicy.CHANNEL_URGENT
        val assistant = ServicePrefs.assistantName(context)
        val displayTitle = title.ifBlank { assistant }
        val preview = BackgroundPolicy.formatNotificationPreview(body).ifBlank { displayTitle }
        val now = System.currentTimeMillis()
        // Only attach custom assistant avatar; never fall back to the app icon as largeIcon.
        val avatar = customAvatarBitmap(context)

        if (!urgent) {
            val entries = synchronized(chatHistory) {
                chatHistory.addLast(ChatEntry(displayTitle, preview, now))
                while (chatHistory.size > MAX_CHAT_HISTORY) {
                    chatHistory.removeFirst()
                }
                chatHistory.toList()
            }
            val builder = NotificationCompat.Builder(context, channel)
                .setSmallIcon(R.drawable.ic_notification_talaria)
                .setColor(BRAND_COLOR)
                .setContentTitle(displayTitle)
                .setContentText(preview)
                .setGroup(GROUP_KEY_CHAT)
                .setNumber(entries.size)
                .setWhen(now)
                .setShowWhen(true)
                .setAutoCancel(true)
                .setVisibility(NotificationCompat.VISIBILITY_PRIVATE)
                .setCategory(NotificationCompat.CATEGORY_MESSAGE)
                .setPriority(NotificationCompat.PRIORITY_DEFAULT)

            if (entries.size == 1) {
                builder.setStyle(
                    NotificationCompat.BigTextStyle()
                        .setBigContentTitle(displayTitle)
                        .bigText(preview),
                )
            } else {
                val me = Person.Builder().setName("我").build()
                val messagingStyle = NotificationCompat.MessagingStyle(me)
                    .setConversationTitle("$assistant · ${entries.size} 条新消息")
                val avatarIcon = avatar?.let { IconCompat.createWithBitmap(it) }
                for (entry in entries) {
                    val personBuilder = Person.Builder().setName(entry.sender)
                    if (avatarIcon != null) personBuilder.setIcon(avatarIcon)
                    messagingStyle.addMessage(entry.text, entry.timestampMs, personBuilder.build())
                }
                builder.setStyle(messagingStyle)
            }
            if (avatar != null) builder.setLargeIcon(avatar)
            launchIntent(context, CHAT_NOTIFICATION_ID, targetId, false)?.let { builder.setContentIntent(it) }
            manager.notify(CHAT_NOTIFICATION_ID, builder.build())
            android.util.Log.d("TalariaBgService", "event=$eventId posted chat channel=$channel count=${entries.size}")
            return
        }

        val entity = if (targetId > 0) targetId else eventId
        val notificationId = BackgroundPolicy.urgentNotificationId(entity)
        val builder = NotificationCompat.Builder(context, channel)
            .setSmallIcon(R.drawable.ic_notification_talaria)
            .setColor(URGENT_COLOR)
            .setContentTitle(displayTitle)
            .setContentText(preview)
            .setStyle(
                NotificationCompat.BigTextStyle()
                    .setBigContentTitle(displayTitle)
                    .bigText(preview),
            )
            .setWhen(now)
            .setShowWhen(true)
            .setAutoCancel(true)
            .setOnlyAlertOnce(true)
            .setVisibility(NotificationCompat.VISIBILITY_PRIVATE)
            .setCategory(NotificationCompat.CATEGORY_ALARM)
            .setPriority(NotificationCompat.PRIORITY_HIGH)
        if (avatar != null) builder.setLargeIcon(avatar)
        launchIntent(context, notificationId, targetId, false)?.let { builder.setContentIntent(it) }
        if (approvalTag != null) {
            builder.setOnlyAlertOnce(true)
            val remaining = approvalDeadlineMs?.minus(System.currentTimeMillis()) ?: 300_000L
            if (remaining <= 0) return
            builder.setTimeoutAfter(remaining)
        }
        // Concurrent prompts share a turn target, but settle independently.
        manager.notify(approvalTag, notificationId, builder.build())
        android.util.Log.d("TalariaBgService", "event=$eventId posted channel=$channel id=$notificationId")
    }

    fun cancelApprovalNotification(context: Context, targetId: Long, approvalTag: String?) {
        if (targetId <= 0L || approvalTag == null) return
        val manager = context.getSystemService(NotificationManager::class.java) ?: return
        manager.cancel(approvalTag, BackgroundPolicy.urgentNotificationId(targetId))
    }
}
