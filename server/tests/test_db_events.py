import sqlite3

import pytest

from talaria_server.db.database import Database
from talaria_server.db.repository import Repository


@pytest.mark.asyncio
async def test_database_initializes_wal_and_all_core_tables(settings):
    db = Database(settings.database_path)
    await db.connect()
    try:
        row = await db.fetchone("PRAGMA journal_mode")
        assert row[0].lower() == "wal"
        rows = await db.fetchall(
            "SELECT name FROM sqlite_master WHERE type='table' ORDER BY name"
        )
        names = {r["name"] for r in rows}
        expected = {
            "messages",
            "context_segments",
            "attachments",
            "feed_items",
            "goals",
            "ideas",
            "spaces",
            "space_kv",
            "events",
            "profile",
            "interactions",
        }
        assert expected.issubset(names)
    finally:
        await db.close()


@pytest.mark.asyncio
async def test_append_event_ids_are_monotonic_and_persisted(settings):
    db = Database(settings.database_path)
    await db.connect()
    repo = Repository(db)
    try:
        e1 = await repo.append_event("test.one", {"n": 1})
        e2 = await repo.append_event(
            "test.two", {"n": 2}, notify={"level": "normal", "title": "Hi", "body": "There"}
        )
        assert e2.event_id > e1.event_id
        assert e2.notify["title"] == "Hi"

        restarted = Repository(db)
        events = await restarted.list_events(since=e1.event_id)
        assert [e.event_id for e in events] == [e2.event_id]
        assert events[0].payload == {"n": 2}
        assert (await restarted.latest_event_id()) == e2.event_id
    finally:
        await db.close()
