package com.talaria.talaria

import android.app.Service
import android.content.Context
import android.content.Intent
import android.net.ConnectivityManager
import android.net.Network
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.util.Log
import androidx.core.content.ContextCompat
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import java.util.concurrent.TimeUnit

class BackgroundConnectionService : Service() {
    private val handler = Handler(Looper.getMainLooper())
    private lateinit var store: BackgroundStore
    private var client: OkHttpClient? = null
    private var socket: WebSocket? = null
    private var connectivityManager: ConnectivityManager? = null
    private var networkCallback: ConnectivityManager.NetworkCallback? = null
    private var reconnectPending = false
    private var connected = false
    private var destroyed = false
    private var attempt = 0
    private var lastEventId = 0L
    private var activeBaseUrl = ""
    private var activeToken = ""

    private val reconnectRunnable = Runnable {
        reconnectPending = false
        if (!destroyed) connectSocket()
    }

    private val heartbeatRunnable = object : Runnable {
        override fun run() {
            if (destroyed) return
            try {
                socket?.send("{\"type\":\"ping\"}")
            } catch (e: Exception) {
                Log.w(TAG, "heartbeat failed: ${e.message}")
            }
            handler.postDelayed(this, HEARTBEAT_INTERVAL_MS)
        }
    }

    override fun onCreate() {
        super.onCreate()
        isRunning = true
        NotificationHelper.ensureChannels(this)
        store = BackgroundStore(this)
        lastEventId = maxOf(store.latestEventId(), ServicePrefs.lastEventId(this))
        client = OkHttpClient.Builder()
            .connectTimeout(10, TimeUnit.SECONDS)
            .readTimeout(0, TimeUnit.MILLISECONDS)
            .pingInterval(30, TimeUnit.SECONDS)
            .retryOnConnectionFailure(true)
            .build()
        registerNetworkCallback()
    }

    /**
     * Android requires a startForeground() call for every startForegroundService()
     * request, including when the service is already running. Call this at the top
     * of every non-stop onStartCommand.
     */
    private fun startForegroundConnection() {
        val status = when {
            connected -> "已连接 · 实时接收主动提醒"
            reconnectPending -> "连接断开，等待重连…"
            else -> "正在连接…"
        }
        try {
            startForeground(
                NotificationHelper.CONNECTION_NOTIFICATION_ID,
                NotificationHelper.connectionNotification(this, status),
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
        if (!ServicePrefs.isConfigured(this)) {
            NotificationHelper.updateConnection(this, "未配置服务器，服务等待配置")
            stopSelf()
            return START_NOT_STICKY
        }

        // Switching servers must not reuse the previous server's event cursor.
        if (ServicePrefs.syncCursorServer(this)) {
            store.clear()
            lastEventId = 0L
        } else {
            lastEventId = maxOf(lastEventId, store.latestEventId(), ServicePrefs.lastEventId(this))
        }

        val currentBase = ServicePrefs.baseUrl(this)
        val currentToken = ServicePrefs.token(this)
        val configChanged =
            (activeBaseUrl.isNotEmpty() && activeBaseUrl != currentBase) ||
                (activeToken.isNotEmpty() && activeToken != currentToken)

        if (configChanged) {
            Log.i(TAG, "config changed, reconnecting websocket")
            reconnectNow()
        } else if (socket == null && !reconnectPending) {
            connectSocket()
        }
        return START_STICKY
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onDestroy() {
        destroyed = true
        isRunning = false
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
        client?.dispatcher?.executorService?.shutdown()
        client = null
        try {
            store.close()
        } catch (_: Exception) {
        }
        super.onDestroy()
    }

    private fun reconnectNow() {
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

    private fun connectSocket() {
        if (destroyed || !ServicePrefs.isConfigured(this)) return
        val baseUrl = ServicePrefs.baseUrl(this)
        val token = ServicePrefs.token(this)
        activeBaseUrl = baseUrl
        activeToken = token
        val since = maxOf(lastEventId, store.latestEventId(), ServicePrefs.lastEventId(this))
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
            if (webSocket !== socket) return
            connected = true
            attempt = 0
            reconnectPending = false
            NotificationHelper.updateConnection(this@BackgroundConnectionService, "已连接 · 实时接收主动提醒")
            handler.removeCallbacks(heartbeatRunnable)
            handler.postDelayed(heartbeatRunnable, HEARTBEAT_INTERVAL_MS)
        }

        override fun onMessage(webSocket: WebSocket, text: String) {
            if (webSocket !== socket) return
            handleEnvelope(text)
        }

        override fun onClosing(webSocket: WebSocket, code: Int, reason: String) {
            if (webSocket !== socket) return
            webSocket.close(1000, null)
            handleDisconnect(webSocket)
        }

        override fun onClosed(webSocket: WebSocket, code: Int, reason: String) {
            if (webSocket !== socket) return
            handleDisconnect(webSocket)
        }

        override fun onFailure(webSocket: WebSocket, t: Throwable, response: Response?) {
            if (webSocket !== socket) return
            Log.w(TAG, "websocket failed: ${t.message}")
            handleDisconnect(webSocket)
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
        NotificationHelper.updateConnection(this, "连接断开，${delaySeconds}s 后重连…")
        handler.removeCallbacks(reconnectRunnable)
        handler.postDelayed(reconnectRunnable, delaySeconds * 1000L)
    }

    private fun handleEnvelope(raw: String) {
        try {
            val event = BackgroundPolicy.parseEnvelope(raw) ?: return
            if (event.eventId > 0) {
                if (event.eventId <= lastEventId) return
                lastEventId = event.eventId
                store.saveEvent(event.eventId, raw)
                ServicePrefs.setLastEventId(this, event.eventId)
            }
            val level = event.notifyLevel ?: return
            // The Flutter UI renders events itself while foregrounded; avoid
            // duplicate system notifications in that case.
            if (ServicePrefs.isAppForeground(this)) return
            if (BackgroundPolicy.channelFor(event.type, level) != null) {
                NotificationHelper.showEventNotification(
                    this,
                    event.eventId,
                    event.type,
                    level,
                    event.notifyTitle,
                    event.notifyBody,
                )
            }
        } catch (e: Exception) {
            Log.w(TAG, "bad event: ${e.message}")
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
        private const val HEARTBEAT_INTERVAL_MS = 45_000L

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
