package com.talaria.talaria

import android.content.Context
import android.database.sqlite.SQLiteDatabase
import android.database.sqlite.SQLiteOpenHelper

/**
 * Durable local event log owned by the Kotlin background layer.
 * It lets WorkManager/boot/service restarts resume from the last event id.
 */
class BackgroundStore(context: Context) :
    SQLiteOpenHelper(context.applicationContext, DB_NAME, null, 1) {

    override fun onCreate(db: SQLiteDatabase) {
        db.execSQL(
            """
            CREATE TABLE events (
                event_id INTEGER PRIMARY KEY,
                envelope TEXT NOT NULL,
                created_at INTEGER NOT NULL
            )
            """.trimIndent()
        )
    }

    override fun onUpgrade(db: SQLiteDatabase, oldVersion: Int, newVersion: Int) {
        // Version 1; future migrations are appended here.
    }

    @Synchronized
    fun saveEvent(eventId: Long, envelope: String) {
        if (eventId <= 0) return
        val values = android.content.ContentValues().apply {
            put("event_id", eventId)
            put("envelope", envelope)
            put("created_at", System.currentTimeMillis())
        }
        writableDatabase.insertWithOnConflict("events", null, values, SQLiteDatabase.CONFLICT_IGNORE)
    }

    @Synchronized
    fun clear() {
        writableDatabase.delete("events", null, null)
    }

    @Synchronized
    fun latestEventId(): Long {
        readableDatabase.rawQuery("SELECT COALESCE(MAX(event_id), 0) FROM events", null).use { c ->
            return if (c.moveToFirst()) c.getLong(0) else 0L
        }
    }

    companion object {
        const val DB_NAME = "talaria_background.db"
    }
}
