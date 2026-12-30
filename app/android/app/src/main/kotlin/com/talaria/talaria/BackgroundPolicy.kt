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
    val targetId: Long,
    val approvalTag: String?,
    val approvalDeadlineMs: Long?,
)

/**
 * Pure policy helpers shared by the background service and JVM unit tests.
 */
object BackgroundPolicy {
    const val CHANNEL_URGENT = "urgent_alerts"
    const val CHANNEL_PROACTIVE = "proactive_chat"
    const val CHANNEL_FEED = "feed_updates"
    const val CHANNEL_CONNECTION = "background_keepalive_v2"
    const val LEGACY_CHANNEL_CONNECTION = "connection_service"

    // Reuse the installed channel so Android retains user overrides, including a block.
    fun connectionChannelId(hasLegacy: Boolean, hasCurrent: Boolean): String =
        if (hasLegacy && !hasCurrent) LEGACY_CHANNEL_CONNECTION else CHANNEL_CONNECTION

    // A blocked channel remains reachable so the user can enable it again.
    fun canOpenConnectionSettings(blocked: Boolean, foregroundPosted: Boolean): Boolean =
        blocked || foregroundPosted

    private val backoff = longArrayOf(1, 2, 4, 8, 16, 30)

    fun shouldUpdateConnectionNotification(previousStatus: String?, nextStatus: String): Boolean =
        previousStatus != nextStatus

    fun backoffSeconds(attempt: Int): Long = backoff[attempt.coerceIn(0, backoff.size - 1)]

    /**
     * Maps a server notification level + event type to an Android channel.
     * Returns null when the event should not surface a notification.
     * Feed events are strictly silent and never surface OS notifications.
     * Dangerous-tool approval prompts always escalate to [CHANNEL_URGENT]
     * ("重要提醒") whenever a non-silent notify level is attached.
     */
    fun channelFor(type: String, level: String): String? {
        if (type.startsWith("feed.") || type == "turn.approval_resolved") return null
        val lvl = level.trim().lowercase()
        if (lvl.isEmpty() || lvl == "silent") return null
        if (type == "turn.approval_required") return CHANNEL_URGENT
        return when (lvl) {
            "urgent" -> CHANNEL_URGENT
            "important" -> CHANNEL_PROACTIVE
            else -> CHANNEL_PROACTIVE
        }
    }

    fun urgentNotificationId(entityId: Long): Int =
        10_000 + (entityId % 100_000_000).toInt() * 2

    fun shouldNotify(mode: String, foreground: Boolean, interactive: Boolean, locked: Boolean): Boolean =
        mode != "off" && (mode == "always" || !foreground || !interactive || locked)

    /**
     * Detects half-open / silently dropped WebSocket connections where no
     * inbound frame (including pong) has arrived within [staleThresholdMs].
     */
    fun isConnectionStale(
        lastInboundElapsedMs: Long,
        nowElapsedMs: Long,
        staleThresholdMs: Long = 65_000L,
    ): Boolean {
        if (lastInboundElapsedMs <= 0L) return false
        return nowElapsedMs - lastInboundElapsedMs >= staleThresholdMs
    }

    /**
     * Strips lightweight Markdown syntax so notification previews read cleanly
     * without raw brackets, asterisks, or heading markers.
     */
    fun formatNotificationPreview(raw: String, maxChars: Int = 220): String {
        val cleaned = raw
            .replace(Regex("!\\[([^\\]]*)\\]\\([^)]*\\)"), "[$1]")
            .replace(Regex("\\[([^\\]]+)\\]\\([^)]*\\)"), "$1")
            .replace(Regex("(?m)^\\s{0,3}#{1,6}\\s+"), "")
            .replace(Regex("(?m)^\\s*>\\s?"), "")
            .replace(Regex("```[a-zA-Z0-9_-]*\\s*"), "")
            .replace("```", "")
            .replace(Regex("(\\*\\*|__|~~|`)(.*?)\\1"), "$2")
            .replace(Regex("\\*([^\\*\\n]+)\\*"), "$1")
            .replace(Regex("(?<![\\p{L}\\p{N}_])_([^_\\n]+)_(?![\\p{L}\\p{N}_])"), "$1")
            .replace(Regex("[ \\t]+"), " ")
            .replace(Regex("\\n{3,}"), "\n\n")
            .trim()
        if (cleaned.length <= maxChars) return cleaned
        return cleaned.take(maxChars - 1).trimEnd() + "…"
    }

    // A missing snapshot is not evidence that the server has no events.
    // Reconnects keep their own cursor even if the UI snapshot is newer.
    fun connectionCursor(
        base: String, previousBase: String?, previousCursor: Long,
        snapshotBase: String?, snapshot: Long?,
    ): Long? = when {
        base == previousBase -> previousCursor
        base == snapshotBase -> snapshot?.takeIf { it >= 0 }
        else -> null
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
     * Resolves an assistant avatar URL (absolute http/https or server-relative path)
     * against [baseUrl]. Rejects empty strings and non-http schemes (e.g. file://).
     */
    fun resolveAvatarUrl(baseUrl: String, avatarUrl: String): String? {
        val raw = avatarUrl.trim()
        if (raw.isEmpty()) return null
        if (raw.startsWith("https://") || raw.startsWith("http://")) {
            return raw
        }
        if (raw.startsWith("/")) {
            val base = baseUrl.trim().trimEnd('/')
            if (base.startsWith("https://") || base.startsWith("http://")) {
                return "$base$raw"
            }
        }
        return null
    }

    /**
     * Returns true only when [resolvedAvatarUrl] shares the same origin as [baseUrl],
     * ensuring Bearer tokens are never sent to third-party image hosts.
     */
    fun shouldAttachBearerToken(baseUrl: String, resolvedAvatarUrl: String): Boolean {
        val base = baseUrl.trim().trimEnd('/')
        if (base.isEmpty()) return false
        return resolvedAvatarUrl == base || resolvedAvatarUrl.startsWith("$base/")
    }

    // Python may serialize seconds with no fraction or with microseconds.
    // SimpleDateFormat interprets SSS as a millisecond number, not a fraction.
    private val approvalTime = Regex(
        """(\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2})(?:\.(\d{1,9}))?(Z|[+-]\d{2}:\d{2})"""
    )

    private fun approvalDeadline(value: String): Long? {
        val (seconds, fraction, zone) = approvalTime.matchEntire(value)?.destructured ?: return null
        val millis = fraction.take(3).padEnd(3, '0')
        return runCatching {
            java.text.SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss.SSSXXX", java.util.Locale.US)
                .apply { isLenient = false }
                .parse("$seconds.$millis$zone")?.time
        }.getOrNull()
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
            val payload = obj.optJSONObject("payload")
            val targetId = if (type.startsWith("feed.")) {
                payload?.optLong("feed_item_id", 0L) ?: 0L
            } else {
                val msgId = payload?.optLong("message_id", 0L) ?: 0L
                if (msgId > 0L) msgId else payload?.optLong("turn_id", 0L) ?: 0L
            }
            val approval = payload?.optJSONObject("approval")
            val requestId = (approval?.opt("approval_id") as? String).orEmpty().trim()
                .ifBlank { (approval?.opt("request_id") as? String).orEmpty().trim() }
            val deadline = approval?.optString("expires_at").orEmpty()
            ParsedEvent(
                approvalTag = if (type.startsWith("turn.approval_")) "approval:$targetId:$requestId" else null,
                approvalDeadlineMs = approvalDeadline(deadline),
                targetId = targetId,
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
    private const val KEY_ASSISTANT_AVATAR = "assistant_avatar_url"
    private const val KEY_ENABLED = "enabled"
    private const val KEY_LAST_EVENT = "last_event_id"
    @Volatile private var visible = false
    fun notificationMode(context: Context) = prefs(context).getString("notifications", "background") ?: "background"
    fun setNotificationMode(context: Context, mode: String) {
        prefs(context).edit().putString("notifications", mode).apply()
    }
    private const val KEY_CURSOR_BASE = "cursor_base_url"

    private fun prefs(context: Context): SharedPreferences =
        context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    fun baseUrl(context: Context): String = prefs(context).getString(KEY_BASE_URL, "")?.trim().orEmpty()
    fun token(context: Context): String = prefs(context).getString(KEY_TOKEN, "")?.trim().orEmpty()
    fun assistantName(context: Context): String = prefs(context).getString(KEY_ASSISTANT, "Hermes")?.ifBlank { "Hermes" } ?: "Hermes"
    fun assistantAvatarUrl(context: Context): String = prefs(context).getString(KEY_ASSISTANT_AVATAR, "")?.trim().orEmpty()
    fun isConfigured(context: Context): Boolean = baseUrl(context).isNotEmpty() && token(context).isNotEmpty()
    fun isEnabled(context: Context): Boolean = prefs(context).getBoolean(KEY_ENABLED, true)
    fun lastEventId(context: Context): Long = prefs(context).getLong(KEY_LAST_EVENT, 0L)

    fun setEnabled(context: Context, enabled: Boolean) {
        prefs(context).edit().putBoolean(KEY_ENABLED, enabled).apply()
    }

    fun setAppForeground(foreground: Boolean) {
        visible = foreground
    }

    fun isAppForeground(): Boolean = visible

    fun saveConfig(
        context: Context,
        baseUrl: String,
        token: String,
        assistantName: String?,
        assistantAvatarUrl: String? = null,
    ) {
        val editor = prefs(context).edit()
            .putString(KEY_BASE_URL, baseUrl.trim())
            .putString(KEY_TOKEN, token.trim())
        if (baseUrl.trim() != ServicePrefs.baseUrl(context)) {
            editor.remove("bootstrap_server").remove("bootstrap_cursor")
        }
        if (!assistantName.isNullOrBlank()) editor.putString(KEY_ASSISTANT, assistantName.trim())
        if (assistantAvatarUrl != null) editor.putString(KEY_ASSISTANT_AVATAR, assistantAvatarUrl.trim())
        editor.apply()
    }

    fun setBootstrap(context: Context, baseUrl: String, cursor: Long) {
        if (cursor < 0 || baseUrl != ServicePrefs.baseUrl(context)) return
        prefs(context).edit().putString("bootstrap_server", baseUrl)
            .putLong("bootstrap_cursor", cursor).apply()
    }

    fun connectionCursor(context: Context): Long? {
        val p = prefs(context)
        return BackgroundPolicy.connectionCursor(
            baseUrl(context), p.getString(KEY_CURSOR_BASE, null), lastEventId(context),
            p.getString("bootstrap_server", null), p.getLong("bootstrap_cursor", -1L),
        )
    }

    fun cursorServer(context: Context): String? = prefs(context).getString(KEY_CURSOR_BASE, null)

    fun bindCursor(context: Context, base: String, cursor: Long) {
        prefs(context).edit().putString(KEY_CURSOR_BASE, base).putLong(KEY_LAST_EVENT, cursor).apply()
    }

    fun setLastEventId(context: Context, eventId: Long) {
        if (eventId <= 0) return
        val p = prefs(context)
        if (eventId > p.getLong(KEY_LAST_EVENT, 0L)) {
            p.edit().putLong(KEY_LAST_EVENT, eventId).apply()
        }
    }
}
