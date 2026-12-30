package com.talaria.talaria

import android.app.AlarmManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.net.ConnectivityManager
import android.net.Network
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.os.SystemClock
import android.util.Log
import androidx.core.content.ContextCompat
import okhttp3.Call
import okhttp3.Callback
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import org.json.JSONObject
import java.io.IOException
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger

class BackgroundConnectionService : Service() {
    private val handler = Handler(Looper.getMainLooper())
    private lateinit var store: BackgroundStore
    private var client: OkHttpClient? = null
    private var socket: WebSocket? = null
    private var snapshotCall: Call? = null
    private var connectivityManager: ConnectivityManager? = null
    private var networkCallback: ConnectivityManager.NetworkCallback? = null
    private var wakeLock: PowerManager.WakeLock? = null
    private val wakeLockGuard = Any()
    private val wakeLockRefs = AtomicInteger(0)
    private var reconnectPending = false
    private var connected = false
    private var destroyed = false
    private var attempt = 0
    private var lastEventId = 0L
    private var lastInboundElapsedMs = 0L
    private var activeBaseUrl = ""
    private var activeToken = ""

    private val reconnectRunnable = Runnable {
        reconnectPending = false
        if (!destroyed) connectSocket()
    }

    private val heartbeatRunnable = object : Runnable {
        override fun run() {
            if (destroyed) return
            val current = socket
            if (connected && current != null) {
                val now = SystemClock.elapsedRealtime()
                if (BackgroundPolicy.isConnectionStale(lastInboundElapsedMs, now, HEARTBEAT_STALE_MS)) {
                    Log.w(TAG, "websocket stale (no inbound frame for ${now - lastInboundElapsedMs}ms), forcing reconnect")
                    socket = null
                    try {
                        current.cancel()
                    } catch (_: Exception) {
                    }
                    handleDisconnect(null)
                    return
                }
                try {
                    if (!current.send("{\"type\":\"ping\"}")) {
                        Log.w(TAG, "heartbeat send returned false, forcing reconnect")
                        socket = null
                        try {
                            current.cancel()
                        } catch (_: Exception) {
                        }
                        handleDisconnect(null)
                        return
                    }
                } catch (e: Exception) {
                    Log.w(TAG, "heartbeat failed: ${e.message}")
                }
            }
            handler.postDelayed(this, HEARTBEAT_INTERVAL_MS)
        }
    }

    override fun onCreate() {
        super.onCreate()
        isRunning = true
        NotificationHelper.resetConnectionStatus()
        store = BackgroundStore(this)
        lastEventId = maxOf(store.latestEventId(), ServicePrefs.lastEventId(this))
        client = OkHttpClient.Builder()
            .connectTimeout(10, TimeUnit.SECONDS)
            .readTimeout(0, TimeUnit.MILLISECONDS)
            .pingInterval(25, TimeUnit.SECONDS)
            .retryOnConnectionFailure(true)
            .build()
        val pm = getSystemService(PowerManager::class.java)
        wakeLock = pm?.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "talaria:bg_ws")?.apply {
            setReferenceCounted(false)
        }
        registerNetworkCallback()
    }

    private fun acquireBriefWakeLock(timeoutMs: Long = 8_000L) {
        synchronized(wakeLockGuard) {
            try {
                wakeLockRefs.incrementAndGet()
                wakeLock?.acquire(timeoutMs)
            } catch (_: Exception) {
            }
        }
    }

    private fun releaseWakeLock(force: Boolean = false) {
        synchronized(wakeLockGuard) {
            try {
                if (force) {
                    wakeLockRefs.set(0)
                    if (wakeLock?.isHeld == true) wakeLock?.release()
                    return
                }
                val remaining = wakeLockRefs.updateAndGet { current -> if (current > 0) current - 1 else 0 }
                if (remaining == 0 && wakeLock?.isHeld == true) {
                    wakeLock?.release()
                }
            } catch (_: Exception) {
            }
        }
    }

    private fun keepalivePendingIntent(): PendingIntent {
        val intent = Intent(this, BackgroundConnectionService::class.java).apply {
            action = ACTION_KEEPALIVE
        }
        val flags = PendingIntent.FLAG_UPDATE_CURRENT or
            (if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) PendingIntent.FLAG_IMMUTABLE else 0)
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            PendingIntent.getForegroundService(this, KEEPALIVE_REQUEST_CODE, intent, flags)
        } else {
            PendingIntent.getService(this, KEEPALIVE_REQUEST_CODE, intent, flags)
        }
    }

    private fun scheduleKeepaliveAlarm() {
        if (destroyed || !ServicePrefs.isConfigured(this) || !ServicePrefs.isEnabled(this)) return
        val am = getSystemService(AlarmManager::class.java) ?: return
        val triggerAt = SystemClock.elapsedRealtime() + KEEPALIVE_ALARM_INTERVAL_MS
        val pi = keepalivePendingIntent()
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                am.setAndAllowWhileIdle(AlarmManager.ELAPSED_REALTIME_WAKEUP, triggerAt, pi)
            } else {
                am.set(AlarmManager.ELAPSED_REALTIME_WAKEUP, triggerAt, pi)
            }
        } catch (e: Exception) {
            Log.w(TAG, "scheduleKeepaliveAlarm failed: ${e.message}")
        }
    }

    private fun cancelKeepaliveAlarm() {
        try {
            val am = getSystemService(AlarmManager::class.java) ?: return
            am.cancel(keepalivePendingIntent())
        } catch (_: Exception) {
        }
    }

    private fun connectionStatusText(): String = when {
        connected -> "保持消息实时接收"
        reconnectPending -> "正在恢复连接…"
        else -> "正在连接…"
    }

    /**
     * Android requires a startForeground() call for every startForegroundService()
     * request, including when the service is already running. Call this at the top
     * of every non-stop onStartCommand.
     */
    private fun startForegroundConnection() {
        try {
            NotificationHelper.ensureConnectionChannel(this)
            startForeground(
                NotificationHelper.CONNECTION_NOTIFICATION_ID,
                NotificationHelper.connectionNotification(this, connectionStatusText()),
            )
        } catch (e: Exception) {
            Log.e(TAG, "startForeground failed: ${e.message}")
        }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_STOP) {
            stopSelf()
            return START_NOT_STICKY
        }
        startForegroundConnection()
        if (!ServicePrefs.isConfigured(this) || !ServicePrefs.isEnabled(this)) {
            cancelKeepaliveAlarm()
            if (!ServicePrefs.isConfigured(this)) {
                NotificationHelper.updateConnection(this, "未配置服务器，服务等待配置")
            }
            stopSelf()
            return START_NOT_STICKY
        }

        val currentBase = ServicePrefs.baseUrl(this)
        val currentToken = ServicePrefs.token(this)
        val configChanged =
            (activeBaseUrl.isNotEmpty() && activeBaseUrl != currentBase) ||
                (activeToken.isNotEmpty() && activeToken != currentToken)

        if (configChanged) {
            Log.i(TAG, "config changed, reconnecting websocket")
            reconnectNow()
        } else if (intent?.action == ACTION_KEEPALIVE) {
            acquireBriefWakeLock(10_000L)
            try {
                val current = socket
                val now = SystemClock.elapsedRealtime()
                if (current == null) {
                    if (!reconnectPending) connectSocket()
                } else if (!connected || BackgroundPolicy.isConnectionStale(lastInboundElapsedMs, now, HEARTBEAT_STALE_MS)) {
                    Log.w(TAG, "keepalive detected stale/unopened socket, reconnecting")
                    socket = null
                    try {
                        current.cancel()
                    } catch (_: Exception) {
                    }
                    handleDisconnect(null)
                } else {
                    try {
                        if (!current.send("{\"type\":\"ping\"}")) {
                            socket = null
                            current.cancel()
                            handleDisconnect(null)
                        }
                    } catch (_: Exception) {
                        socket = null
                        handleDisconnect(null)
                    }
                }
            } finally {
                releaseWakeLock()
            }
        } else if (socket == null && !reconnectPending) {
            connectSocket()
        }
        scheduleKeepaliveAlarm()
        return START_STICKY
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onDestroy() {
        destroyed = true
        isRunning = false
        cancelKeepaliveAlarm()
        releaseWakeLock(force = true)
        handler.removeCallbacksAndMessages(null)
        val current = socket
        socket = null
        try {
            current?.close(1000, "service stopped")
        } catch (_: Exception) {
        }
        try {
            networkCallback?.let { connectivityManager?.unregisterNetworkCallback(it) }
        } catch (_: Exception) {
        }
        snapshotCall?.cancel()
        snapshotCall = null
        client?.dispatcher?.executorService?.shutdown()
        client = null
        try {
            store.close()
        } catch (_: Exception) {
        }
        super.onDestroy()
    }

    private fun reconnectNow() {
        snapshotCall?.cancel()
        snapshotCall = null
        handler.removeCallbacks(heartbeatRunnable)
        handler.removeCallbacks(reconnectRunnable)
        reconnectPending = false
        connected = false
        attempt = 0
        val previous = socket
        socket = null
        try {
            previous?.close(1000, "config changed")
        } catch (_: Exception) {
        }
        connectSocket()
    }

    // The service may start before Flutter has loaded history, or without
    // Flutter at boot. Fetch only the watermark, never replay from a guessed 0.
    private fun fetchSnapshot(base: String, token: String) {
        val request = try {
            Request.Builder().url(base.trimEnd('/') + "/api/v1/events?limit=1")
                .header("Authorization", "Bearer $token").build()
        } catch (_: IllegalArgumentException) {
            scheduleReconnect()
            return
        }
        val call = client?.newCall(request) ?: return
        snapshotCall = call
        call.timeout().timeout(15, TimeUnit.SECONDS)
        fun complete(cursor: Long?) {
            handler.post {
                if (destroyed || call !== snapshotCall) return@post
                snapshotCall = null
                if (base != ServicePrefs.baseUrl(this) || token != ServicePrefs.token(this)) return@post
                if (cursor == null || cursor < 0) {
                    scheduleReconnect()
                    return@post
                }
                ServicePrefs.setBootstrap(this, base, cursor)
                connectSocket()
            }
        }
        call.enqueue(object : Callback {
            override fun onFailure(call: Call, e: IOException) = complete(null)
            override fun onResponse(call: Call, response: Response) {
                val cursor = runCatching {
                    response.use {
                        if (!it.isSuccessful) return@use null
                        JSONObject(it.body?.string().orEmpty()).getLong("latest_event_id")
                    }
                }.getOrNull()
                complete(cursor)
            }
        })
    }

    private fun connectSocket() {
        if (destroyed || !ServicePrefs.isConfigured(this) || !ServicePrefs.isEnabled(this)) return
        val baseUrl = ServicePrefs.baseUrl(this)
        val token = ServicePrefs.token(this)
        activeBaseUrl = baseUrl
        activeToken = token
        // Every entry point, including network callbacks and boot, needs a
        // cursor for this server before opening a replay-capable socket.
        val cursor = ServicePrefs.connectionCursor(this)
        if (cursor == null) {
            if (snapshotCall == null) fetchSnapshot(baseUrl, token)
            return
        }
        snapshotCall?.cancel()
        snapshotCall = null
        if (ServicePrefs.cursorServer(this) != baseUrl) {
            store.clear()
            lastEventId = cursor
            ServicePrefs.bindCursor(this, baseUrl, cursor)
        }
        val since = maxOf(lastEventId, store.latestEventId(), cursor)
        val url = BackgroundPolicy.wsUrl(baseUrl, since)
        val request = Request.Builder()
            .url(url)
            .header("Authorization", "Bearer $token")
            .build()
        handler.removeCallbacks(reconnectRunnable)
        reconnectPending = false
        val previous = socket
        socket = null
        try {
            previous?.close(1000, "reconnecting")
        } catch (_: Exception) {
        }
        try {
            socket = client?.newWebSocket(request, listener)
        } catch (e: Exception) {
            Log.w(TAG, "connect failed: ${e.message}")
            scheduleReconnect()
        }
    }

    private val listener = object : WebSocketListener() {
        override fun onOpen(webSocket: WebSocket, response: Response) {
            handler.post {
                if (destroyed || webSocket !== socket) return@post
                connected = true
                attempt = 0
                reconnectPending = false
                lastInboundElapsedMs = SystemClock.elapsedRealtime()
                NotificationHelper.updateConnection(this@BackgroundConnectionService, connectionStatusText())
                handler.removeCallbacks(heartbeatRunnable)
                handler.postDelayed(heartbeatRunnable, HEARTBEAT_INTERVAL_MS)
                scheduleKeepaliveAlarm()
            }
        }

        override fun onMessage(webSocket: WebSocket, text: String) {
            acquireBriefWakeLock(5_000L)
            handler.post {
                try {
                    if (!destroyed && webSocket === socket &&
                        activeBaseUrl == ServicePrefs.baseUrl(this@BackgroundConnectionService) &&
                        activeToken == ServicePrefs.token(this@BackgroundConnectionService)
                    ) {
                        lastInboundElapsedMs = SystemClock.elapsedRealtime()
                        handleEnvelope(text)
                    }
                } finally {
                    releaseWakeLock()
                }
            }
        }

        override fun onClosing(webSocket: WebSocket, code: Int, reason: String) {
            handler.post {
                if (webSocket !== socket) return@post
                webSocket.close(1000, null)
                handleDisconnect(webSocket)
            }
        }

        override fun onClosed(webSocket: WebSocket, code: Int, reason: String) {
            handler.post {
                if (webSocket !== socket) return@post
                handleDisconnect(webSocket)
            }
        }

        override fun onFailure(webSocket: WebSocket, t: Throwable, response: Response?) {
            handler.post {
                if (webSocket !== socket) return@post
                Log.w(TAG, "websocket failed: ${t.message}")
                handleDisconnect(webSocket)
            }
        }
    }

    private fun handleDisconnect(webSocket: WebSocket? = null) {
        if (webSocket != null && webSocket !== socket) return
        socket = null
        connected = false
        handler.removeCallbacks(heartbeatRunnable)
        if (!destroyed) scheduleReconnect()
    }

    private fun scheduleReconnect() {
        if (destroyed || reconnectPending) return
        val delaySeconds = BackgroundPolicy.backoffSeconds(attempt)
        attempt = (attempt + 1).coerceAtMost(10)
        reconnectPending = true
        NotificationHelper.updateConnection(this, connectionStatusText())
        handler.removeCallbacks(reconnectRunnable)
        handler.postDelayed(reconnectRunnable, delaySeconds * 1000L)
    }

    private fun handleEnvelope(raw: String) {
        try {
            val event = BackgroundPolicy.parseEnvelope(raw) ?: return
            Log.d(TAG, "received event=" + event.eventId + " cursor=$lastEventId type=" + event.type)
            if (event.eventId > 0 && event.eventId <= lastEventId) return
            // A process restart must not skip a cancellation after persisting
            // its cursor. Replaying notify/cancel with the same tag is safe.
            try {
                showOrCancelNotification(event)
            } finally {
                if (event.eventId > 0) {
                    store.saveEvent(event.eventId, raw)
                    ServicePrefs.setLastEventId(this, event.eventId)
                    lastEventId = event.eventId
                }
            }
        } catch (e: Exception) {
            Log.w(TAG, "bad event: ${e.message}")
        }
    }

    private fun showOrCancelNotification(event: ParsedEvent) {
        if (event.type == "turn.approval_resolved") {
            NotificationHelper.cancelApprovalNotification(this, event.targetId, event.approvalTag)
            return
        }
        val level = event.notifyLevel ?: return
        val mode = ServicePrefs.notificationMode(this)
        val foreground = ServicePrefs.isAppForeground()
        val interactive = getSystemService(android.os.PowerManager::class.java).isInteractive
        val locked = getSystemService(android.app.KeyguardManager::class.java).isKeyguardLocked
        val channel = BackgroundPolicy.channelFor(event.type, level) ?: return
        val manager = getSystemService(android.app.NotificationManager::class.java)
        val importance = if (android.os.Build.VERSION.SDK_INT >= 26) manager.getNotificationChannel(channel)?.importance else null
        val enabled = androidx.core.app.NotificationManagerCompat.from(this).areNotificationsEnabled()
        Log.d(TAG, "event=" + event.eventId + " mode=$mode foreground=$foreground interactive=$interactive locked=$locked enabled=$enabled channel=$channel importance=$importance")
        if (!enabled || importance == 0 || !BackgroundPolicy.shouldNotify(mode, foreground, interactive, locked)) return
        if (BackgroundPolicy.channelFor(event.type, level) != null) {
            NotificationHelper.showEventNotification(
                this,
                event.eventId,
                event.targetId,
                event.type,
                level,
                event.notifyTitle,
                event.notifyBody,
                event.approvalTag,
                event.approvalDeadlineMs,
            )
        }
    }

    private fun registerNetworkCallback() {
        try {
            val cm = getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager ?: return
            connectivityManager = cm
            val callback = object : ConnectivityManager.NetworkCallback() {
                override fun onAvailable(network: Network) {
                    handler.post {
                        if (destroyed) return@post
                        handler.removeCallbacks(reconnectRunnable)
                        reconnectPending = false
                        attempt = 0
                        if (socket == null) connectSocket()
                    }
                }

                override fun onLost(network: Network) {
                    handler.post {
                        if (!destroyed) {
                            val current = socket
                            socket = null
                            try {
                                current?.cancel()
                            } catch (_: Exception) {
                            }
                            handleDisconnect(null)
                        }
                    }
                }
            }
            networkCallback = callback
            cm.registerDefaultNetworkCallback(callback)
        } catch (e: Exception) {
            Log.w(TAG, "network callback unavailable: ${e.message}")
        }
    }

    companion object {
        private const val TAG = "TalariaBgService"
        const val ACTION_START = "com.talaria.talaria.action.START_CONNECTION"
        const val ACTION_STOP = "com.talaria.talaria.action.STOP_CONNECTION"
        const val ACTION_KEEPALIVE = "com.talaria.talaria.action.KEEPALIVE"
        private const val KEEPALIVE_REQUEST_CODE = 4001
        private const val HEARTBEAT_INTERVAL_MS = 25_000L
        private const val HEARTBEAT_STALE_MS = 65_000L
        private const val KEEPALIVE_ALARM_INTERVAL_MS = 60_000L

        @Volatile
        var isRunning: Boolean = false
            private set

        fun start(context: Context) {
            try {
                val intent = Intent(context.applicationContext, BackgroundConnectionService::class.java).apply {
                    action = ACTION_START
                }
                ContextCompat.startForegroundService(context.applicationContext, intent)
            } catch (e: Exception) {
                Log.e(TAG, "unable to start service: ${e.message}")
            }
        }

        fun probe(context: Context) {
            if (!ServicePrefs.isConfigured(context) || !ServicePrefs.isEnabled(context)) return
            try {
                val intent = Intent(context.applicationContext, BackgroundConnectionService::class.java).apply {
                    action = ACTION_KEEPALIVE
                }
                ContextCompat.startForegroundService(context.applicationContext, intent)
            } catch (e: Exception) {
                Log.w(TAG, "unable to probe service: ${e.message}")
            }
        }

        fun stop(context: Context) {
            try {
                val intent = Intent(context.applicationContext, BackgroundConnectionService::class.java).apply {
                    action = ACTION_STOP
                }
                context.applicationContext.startService(intent)
                context.applicationContext.stopService(intent)
            } catch (_: Exception) {
            }
        }
    }
}
