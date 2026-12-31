package com.talaria.talaria

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.provider.OpenableColumns
import androidx.core.content.IntentCompat
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.io.IOException
import java.util.UUID

/**
 * Android Share Sheet intake. Copies shared content URIs into the app's
 * private inbox (so they remain readable after the temporary grant expires)
 * and persists the pending payload until Flutter consumes it.
 */
object ShareInbox {
    private const val PREFS = "talaria_share"
    private const val KEY_PENDING = "pending_share"
    private const val MAX_FILE_BYTES = 100L * 1024L * 1024L
    private const val MAX_FILES = 20

    @Suppress("DEPRECATION")
    fun handleShareIntent(context: Context, intent: Intent?): Map<String, Any>? {
        if (intent == null) return null
        val action = intent.action ?: return null
        if (action != Intent.ACTION_SEND && action != Intent.ACTION_SEND_MULTIPLE) return null

        val text = intentText(intent, Intent.EXTRA_TEXT)
        val subject = intentText(intent, Intent.EXTRA_SUBJECT)
        val url = extractUrl(text).ifEmpty { extractUrl(subject) }

        val uris = mutableListOf<Uri>()
        if (action == Intent.ACTION_SEND) {
            IntentCompat.getParcelableExtra(intent, Intent.EXTRA_STREAM, Uri::class.java)?.let { uris.add(it) }
        } else {
            val streamList = if (android.os.Build.VERSION.SDK_INT >= 33) {
                intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM, Uri::class.java)
            } else {
                intent.getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM)
            }
            streamList?.let { uris.addAll(it) }
        }
        intent.clipData?.let { clip ->
            for (i in 0 until clip.itemCount) {
                clip.getItemAt(i).uri?.let { uris.add(it) }
            }
        }

        val filePaths = mutableListOf<String>()
        val distinct = uris.distinct()
        if (distinct.size > MAX_FILES) return null
        var bytes = 0L
        for (uri in distinct) {
            val copied = copyToInbox(context, uri)
            if (copied != null) {
                filePaths.add(copied)
                bytes += File(copied).length()
            }
            if (copied == null || bytes > 200L * 1024L * 1024L) {
                filePaths.forEach { File(it).parentFile?.deleteRecursively() }
                return null
            }
        }

        if (text.isEmpty() && subject.isEmpty() && url.isEmpty() && filePaths.isEmpty()) return null
        val payload = mapOf(
            "text" to text,
            "url" to url,
            "subject" to subject,
            "filePaths" to filePaths,
        )
        savePending(context, payload)
        return payload
    }

    fun pending(context: Context): Map<String, Any>? {
        val raw = context.applicationContext
            .getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            .getString(KEY_PENDING, null) ?: return null
        return try {
            val obj = JSONObject(raw)
            val paths = mutableListOf<String>()
            val arr = obj.optJSONArray("filePaths") ?: JSONArray()
            for (i in 0 until arr.length()) {
                val path = arr.optString(i)
                if (path.isNotEmpty()) paths.add(path)
            }
            mapOf(
                "text" to obj.optString("text", ""),
                "url" to obj.optString("url", ""),
                "subject" to obj.optString("subject", ""),
                "filePaths" to paths,
            )
        } catch (_: Exception) {
            null
        }
    }

    fun consume(context: Context) {
        context.applicationContext
            .getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            .edit()
            .remove(KEY_PENDING)
            .apply()
    }

    private fun savePending(context: Context, payload: Map<String, Any>) {
        val obj = JSONObject()
        obj.put("text", payload["text"] as String)
        obj.put("url", payload["url"] as String)
        obj.put("subject", payload["subject"] as String)
        val arr = JSONArray()
        @Suppress("UNCHECKED_CAST")
        (payload["filePaths"] as List<String>).forEach { arr.put(it) }
        obj.put("filePaths", arr)
        context.applicationContext
            .getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            .edit()
            .putString(KEY_PENDING, obj.toString())
            .apply()
    }

    internal fun safeFileName(displayName: String): String {
        val cleaned = displayName.replace(Regex("[\\\\/:*?\"<>|\\p{Cntrl}]"), "_")
        val trimmed = cleaned.trim().take(120)
        return if (trimmed.isEmpty() || trimmed == "." || trimmed == "..") "shared_file" else trimmed
    }

    internal fun extractUrl(text: String): String {
        val match = Regex("https?://[^\\s<>\"'，。；：！？、（）【】《》「」『』]+").find(text)?.value ?: return ""
        return match.trimEnd('.', ',', ';', ')', ']', '}', '>', '"', '\'')
    }

    /** Some apps share Spanned/CharSequence text instead of a plain String extra. */
    private fun intentText(intent: Intent, key: String): String {
        val value = intent.getCharSequenceExtra(key) ?: intent.getStringExtra(key)
        return value?.toString()?.trim().orEmpty()
    }

    private fun copyToInbox(context: Context, uri: Uri): String? {
        val displayName = queryDisplayName(context, uri)
            ?: uri.lastPathSegment?.substringAfterLast('/')
            ?: "shared_file"
        val safeName = safeFileName(displayName)
        val folder = File(File(context.filesDir, "share_inbox"), UUID.randomUUID().toString())
        return try {
            if (!folder.isDirectory && !folder.mkdirs()) return null
            val target = File(folder, safeName)
            val input = context.contentResolver.openInputStream(uri)
            if (input == null) {
                folder.deleteRecursively()
                return null
            }
            input.use { inp ->
                target.outputStream().use { out ->
                    val buffer = ByteArray(64 * 1024)
                    var total = 0L
                    while (true) {
                        val read = inp.read(buffer)
                        if (read < 0) break
                        total += read
                        if (total > MAX_FILE_BYTES) throw IOException("shared file exceeds 100 MB")
                        out.write(buffer, 0, read)
                    }
                }
            }
            if (target.length() <= 0) {
                folder.deleteRecursively()
                null
            } else {
                target.absolutePath
            }
        } catch (_: Exception) {
            folder.deleteRecursively()
            null
        }
    }

    private fun queryDisplayName(context: Context, uri: Uri): String? {
        return try {
            context.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val index = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                    if (index >= 0) cursor.getString(index) else null
                } else {
                    null
                }
            }
        } catch (_: Exception) {
            null
        }
    }
}
