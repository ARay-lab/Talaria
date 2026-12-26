package com.talaria.talaria

import android.content.Context
import android.content.SharedPreferences
import org.json.JSONObject

/** Server event fields needed by the background notification pipeline. */
data class ParsedEvent(
    val eventId: Long,
    val type: String,
    val notifyLevel: String?,
    val notifyTitle: String,
    val notifyBody: String,
)

/**
 * Pure policy helpers shared by the background service and JVM unit tests.
 */
object BackgroundPolicy {
    const val CHANNEL_URGENT = "urgent_alerts"
    const val CHANNEL_PROACTIVE = "proactive_chat"
    const val CHANNEL_FEED = "feed_updates"
    const val CHANNEL_CONNECTION = "connection_service"

    private val backoff = longArrayOf(1, 2, 4, 8, 16, 30)

    fun backoffSeconds(attempt: Int): Long = backoff[attempt.coerceIn(0, backoff.size - 1)]

    /**
     * Maps a server notification level + event type to an Android channel.
     * Returns null when the event should not surface a notification.
     */
    fun channelFor(type: String, level: String): String? {
        val lvl = level.trim().lowercase()
        if (lvl.isEmpty() || lvl == "silent") return null
        if (type.startsWith("feed.")) {
            return if (lvl == "urgent" || lvl == "important") CHANNEL_URGENT else CHANNEL_FEED
        }
        return when (lvl) {
            "urgent" -> CHANNEL_URGENT
            "important" -> CHANNEL_PROACTIVE
            else -> CHANNEL_PROACTIVE
        }
    }

    fun wsUrl(baseUrl: String, since: Long): String {
        var base = baseUrl.trim().trimEnd('/')
        base = when {
            base.startsWith("https://") -> "wss://" + base.removePrefix("https://")
            base.startsWith("http://") -> "ws://" + base.removePrefix("http://")
            else -> base
        }
        return "$base/api/v1/ws?since=$since"
    }

    /**
     * Parses a server WSS envelope `{event_id, type, notify, payload}`.
     * Heartbeats/pongs, malformed frames and unknown frames yield null so the
     * service can skip them without crashing or moving the cursor.
     */
    fun parseEnvelope(raw: String): ParsedEvent? {
        return try {
            val obj = JSONObject(raw)
            val type = obj.optString("type", "").trim()
            if (type.isEmpty() || type == "pong" || type == "ping") return null
            val eventId = obj.optLong("event_id", 0L)
            val notify = obj.optJSONObject("notify")
            if (eventId <= 0 && notify == null) return null
            ParsedEvent(
                eventId = eventId,
                type = type,
                notifyLevel = notify?.optString("level", "normal"),
                notifyTitle = notify?.optString("title", "").orEmpty(),
                notifyBody = notify?.optString("body", "").orEmpty(),
            )
        } catch (_: Exception) {
            null
        }
    }
}

object ServicePrefs {
    private const val PREFS = "talaria_native"
    private const val KEY_BASE_URL = "base_url"
    private const val KEY_TOKEN = "token"
    private const val KEY_ASSISTANT = "assistant_name"
    private const val KEY_ENABLED = "enabled"
    private const val KEY_LAST_EVENT = "last_event_id"
    private const val KEY_APP_FOREGROUND = "app_foreground"
    private const val KEY_CURSOR_BASE = "cursor_base_url"

    private fun prefs(context: Context): SharedPreferences =
        context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    fun baseUrl(context: Context): String = prefs(context).getString(KEY_BASE_URL, "")?.trim().orEmpty()
    fun token(context: Context): String = prefs(context).getString(KEY_TOKEN, "")?.trim().orEmpty()
    fun assistantName(context: Context): String = prefs(context).getString(KEY_ASSISTANT, "Hermes")?.ifBlank { "Hermes" } ?: "Hermes"
    fun isConfigured(context: Context): Boolean = baseUrl(context).isNotEmpty() && token(context).isNotEmpty()
    fun isEnabled(context: Context): Boolean = prefs(context).getBoolean(KEY_ENABLED, true)
    fun lastEventId(context: Context): Long = prefs(context).getLong(KEY_LAST_EVENT, 0L)

    fun setEnabled(context: Context, enabled: Boolean) {
        prefs(context).edit().putBoolean(KEY_ENABLED, enabled).apply()
    }

    fun setAppForeground(context: Context, foreground: Boolean) {
        prefs(context).edit().putBoolean(KEY_APP_FOREGROUND, foreground).apply()
    }

    fun isAppForeground(context: Context): Boolean = prefs(context).getBoolean(KEY_APP_FOREGROUND, false)

    fun saveConfig(context: Context, baseUrl: String, token: String, assistantName: String?) {
        val editor = prefs(context).edit()
            .putString(KEY_BASE_URL, baseUrl.trim())
            .putString(KEY_TOKEN, token.trim())
        if (!assistantName.isNullOrBlank()) editor.putString(KEY_ASSISTANT, assistantName.trim())
        editor.apply()
    }

    /**
     * Returns true when the configured server URL changed since the last cursor
     * was stored, resetting the persisted cursor so events from the previous
     * server cannot skip lower event ids on the new server.
     */
    fun syncCursorServer(context: Context): Boolean {
        val p = prefs(context)
        val base = baseUrl(context)
        if (p.getString(KEY_CURSOR_BASE, null) == base) return false
        p.edit()
            .putString(KEY_CURSOR_BASE, base)
            .putLong(KEY_LAST_EVENT, 0L)
            .apply()
        return true
    }

    fun setLastEventId(context: Context, eventId: Long) {
        if (eventId <= 0) return
        val p = prefs(context)
        if (eventId > p.getLong(KEY_LAST_EVENT, 0L)) {
            p.edit().putLong(KEY_LAST_EVENT, eventId).apply()
        }
    }
}
