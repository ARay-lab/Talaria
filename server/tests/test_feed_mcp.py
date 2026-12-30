import json

import pytest


@pytest.mark.asyncio
async def test_feed_create_list_update_read_and_events(app, client, auth_headers):
    r = await client.post(
        "/api/v1/feed",
        headers=auth_headers,
        json={
            "title": "晨间简报",
            "summary": "今日重点",
            "content_md": "## 三条\n- A\n- B",
            "openui_dsl": 'root = Callout("info", "提示")',
            "source_tag": "cron",
            "priority": "important",
        },
    )
    assert r.status_code == 201
    item = r.json()
    assert item["title"] == "晨间简报"
    assert item["is_read"] is False
    feed_id = item["id"]

    r = await client.get("/api/v1/feed", headers=auth_headers)
    assert r.status_code == 200
    body = r.json()
    assert body["unread_count"] == 1
    assert len(body["items"]) == 1

    r = await client.patch(
        f"/api/v1/feed/{feed_id}",
        headers=auth_headers,
        json={"is_read": True, "is_starred": True},
    )
    assert r.status_code == 200
    assert r.json()["is_read"] is True and r.json()["is_starred"] is True

    r = await client.post(f"/api/v1/feed/{feed_id}/read", headers=auth_headers)
    assert r.status_code == 200 and r.json()["is_read"] is True

    r = await client.patch(
        f"/api/v1/feed/{feed_id}", headers=auth_headers, json={"is_archived": True}
    )
    assert r.json()["is_archived"] is True
    r = await client.get("/api/v1/feed", headers=auth_headers)
    assert r.json()["unread_count"] == 0 and r.json()["items"] == []
    r = await client.get("/api/v1/feed?include_archived=true", headers=auth_headers)
    assert len(r.json()["items"]) == 1

    events = (await client.get("/api/v1/events?since=0", headers=auth_headers)).json()["events"]
    feed_types = [e["type"] for e in events if e["type"].startswith("feed.")]
    assert "feed.created" in feed_types
    assert "feed.updated" in feed_types


@pytest.mark.asyncio
async def test_feed_not_found_and_validation(client, auth_headers):
    assert (
        await client.patch("/api/v1/feed/999", headers=auth_headers, json={"is_read": True})
    ).status_code == 404
    r = await client.post("/api/v1/feed", headers=auth_headers, json={"title": ""})
    assert r.status_code == 422


@pytest.mark.asyncio
async def test_feed_feedback_hides_disliked_and_flows_to_mcp(app, client, auth_headers):
    from talaria_server.mcp.tools import list_feed_feedback_tool

    r1 = await client.post(
        "/api/v1/feed",
        headers=auth_headers,
        json={"title": "健康早餐搭配", "summary": "高蛋白快手方案", "source_tag": "briefing"},
    )
    r2 = await client.post(
        "/api/v1/feed",
        headers=auth_headers,
        json={"title": "冗长流水账", "summary": "太多细节", "source_tag": "cron"},
    )
    id1, id2 = r1.json()["id"], r2.json()["id"]
    assert r1.json()["feedback"] is None

    like = await client.post(
        f"/api/v1/feed/{id1}/feedback", headers=auth_headers, json={"feedback": "like"}
    )
    assert like.status_code == 200
    assert like.json()["feedback"] == "like"

    dislike = await client.post(
        f"/api/v1/feed/{id2}/feedback", headers=auth_headers, json={"feedback": "dislike"}
    )
    assert dislike.status_code == 200
    assert dislike.json()["feedback"] == "dislike"
    assert dislike.json()["is_read"] is True

    listing = (await client.get("/api/v1/feed", headers=auth_headers)).json()
    assert [item["id"] for item in listing["items"]] == [id1]
    assert listing["unread_count"] == 1

    with_disliked = (
        await client.get("/api/v1/feed?include_disliked=true", headers=auth_headers)
    ).json()
    assert {item["id"] for item in with_disliked["items"]} == {id1, id2}

    all_fb = await list_feed_feedback_tool(app.state.services, limit=10)
    assert all_fb["count"] == 2
    assert {row["feedback"] for row in all_fb["items"]} == {"like", "dislike"}

    liked_only = await list_feed_feedback_tool(app.state.services, feedback="like")
    assert [row["id"] for row in liked_only["items"]] == [id1]

    # Non-feedback updates (read/star) must not push an older feedback above a newer one.
    await client.post(f"/api/v1/feed/{id1}/read", headers=auth_headers)
    await client.patch(f"/api/v1/feed/{id1}", headers=auth_headers, json={"is_starred": True})
    latest_fb = await list_feed_feedback_tool(app.state.services, limit=1)
    assert [row["id"] for row in latest_fb["items"]] == [id2]

    # Missing or misspelled keys on POST /feedback must be rejected instead of clearing feedback.
    assert (
        await client.post(f"/api/v1/feed/{id2}/feedback", headers=auth_headers, json={})
    ).status_code == 422
    assert (
        await client.post(
            f"/api/v1/feed/{id2}/feedback", headers=auth_headers, json={"feedbak": "like"}
        )
    ).status_code == 422
    assert (await app.state.repo.get_feed_item(id2))["feedback"] == "dislike"

    # Explicit null clears feedback.
    explicit_clear = await client.post(
        f"/api/v1/feed/{id2}/feedback", headers=auth_headers, json={"feedback": None}
    )
    assert explicit_clear.status_code == 200 and explicit_clear.json()["feedback"] is None

    # Out-of-range SQLite INTEGER path IDs return 422 rather than OverflowError.
    too_large_id = 9223372036854775808
    assert (
        await client.post(
            f"/api/v1/feed/{too_large_id}/feedback",
            headers=auth_headers,
            json={"feedback": "like"},
        )
    ).status_code == 422
    assert (
        await client.patch(
            f"/api/v1/feed/{too_large_id}", headers=auth_headers, json={"is_read": True}
        )
    ).status_code == 422

    cleared = await client.patch(
        f"/api/v1/feed/{id1}", headers=auth_headers, json={"feedback": None}
    )
    assert cleared.status_code == 200
    assert cleared.json()["feedback"] is None

    with pytest.raises(ValueError):
        await list_feed_feedback_tool(app.state.services, feedback="love")


@pytest.mark.asyncio
async def test_feed_topic_roundtrip_and_feedback_by_topic(app, client, auth_headers):
    from talaria_server.mcp.tools import list_feed_feedback_tool, publish_feed_tool

    # REST publish with topic + legacy untagged publish.
    tagged = await client.post(
        "/api/v1/feed",
        headers=auth_headers,
        json={
            "title": "睡眠报告",
            "summary": "深睡比例提升",
            "topic": "health",
            "source_tag": "briefing",
        },
    )
    assert tagged.status_code == 201
    tagged_item = tagged.json()
    assert tagged_item["topic"] == "health"
    health_like_id = tagged_item["id"]

    health_dislike = await client.post(
        "/api/v1/feed",
        headers=auth_headers,
        json={"title": "补剂广告", "topic": "  health  ", "source_tag": "briefing"},
    )
    assert health_dislike.status_code == 201
    assert health_dislike.json()["topic"] == "health"
    health_dislike_id = health_dislike.json()["id"]

    tech = await client.post(
        "/api/v1/feed",
        headers=auth_headers,
        json={"title": "本地模型更新", "topic": "ai", "source_tag": "digest"},
    )
    assert tech.status_code == 201
    ai_id = tech.json()["id"]

    untagged = await client.post(
        "/api/v1/feed",
        headers=auth_headers,
        json={"title": "旧式无主题动态"},
    )
    assert untagged.status_code == 201
    assert untagged.json()["topic"] is None
    untagged_id = untagged.json()["id"]

    # topic is returned by GET /feed and optional blank topic normalizes to None.
    listed = (await client.get("/api/v1/feed", headers=auth_headers)).json()["items"]
    by_id = {item["id"]: item for item in listed}
    assert by_id[health_like_id]["topic"] == "health"
    assert by_id[ai_id]["topic"] == "ai"
    assert by_id[untagged_id]["topic"] is None
    blank = await client.post(
        "/api/v1/feed",
        headers=auth_headers,
        json={"title": "空白主题", "topic": "   "},
    )
    assert blank.status_code == 201 and blank.json()["topic"] is None

    # MCP publish tool also accepts and persists topic.
    mcp_item = await publish_feed_tool(
        app.state.services,
        title="财经周报",
        summary="本周市场",
        topic=" finance ",
        source_tag="cron",
    )
    assert mcp_item["topic"] == "finance"
    finance_id = mcp_item["id"]

    # Mark feedback across topics.
    assert (
        await client.post(
            f"/api/v1/feed/{health_like_id}/feedback",
            headers=auth_headers,
            json={"feedback": "like"},
        )
    ).status_code == 200
    assert (
        await client.post(
            f"/api/v1/feed/{health_dislike_id}/feedback",
            headers=auth_headers,
            json={"feedback": "dislike"},
        )
    ).status_code == 200
    assert (
        await client.post(
            f"/api/v1/feed/{ai_id}/feedback",
            headers=auth_headers,
            json={"feedback": "like"},
        )
    ).status_code == 200
    assert (
        await client.post(
            f"/api/v1/feed/{untagged_id}/feedback",
            headers=auth_headers,
            json={"feedback": "dislike"},
        )
    ).status_code == 200
    assert (
        await client.post(
            f"/api/v1/feed/{finance_id}/feedback",
            headers=auth_headers,
            json={"feedback": "like"},
        )
    ).status_code == 200

    # MCP feedback tool includes each item's topic and by_topic aggregates.
    mcp_feedback = await list_feed_feedback_tool(app.state.services, limit=20)
    item_topics = {row["id"]: row["topic"] for row in mcp_feedback["items"]}
    assert item_topics[health_like_id] == "health"
    assert item_topics[ai_id] == "ai"
    assert item_topics[untagged_id] is None
    by_topic = {row["topic"]: row for row in mcp_feedback["by_topic"]}
    assert by_topic["health"]["like_count"] == 1
    assert by_topic["health"]["dislike_count"] == 1
    assert by_topic["health"]["last_feedback_at"]
    assert by_topic["ai"]["like_count"] == 1 and by_topic["ai"]["dislike_count"] == 0
    assert by_topic["finance"]["like_count"] == 1 and by_topic["finance"]["dislike_count"] == 0
    assert by_topic[None]["dislike_count"] == 1

    # REST aggregation endpoint mirrors by_topic and requires auth.
    rest = await client.get("/api/v1/feed/feedback/by-topic", headers=auth_headers)
    assert rest.status_code == 200
    rest_body = rest.json()
    assert rest_body["count"] == len(rest_body["by_topic"])
    rest_by_topic = {row["topic"]: row for row in rest_body["by_topic"]}
    assert rest_by_topic["health"]["like_count"] == 1
    assert rest_by_topic["health"]["dislike_count"] == 1
    assert rest_by_topic["health"]["last_feedback_at"]
    assert rest_by_topic["ai"]["like_count"] == 1
    assert rest_by_topic[None]["dislike_count"] == 1
    assert (await client.get("/api/v1/feed/feedback/by-topic")).status_code == 401


@pytest.mark.asyncio
async def test_feed_feedback_atomicity_under_concurrency_and_event_failure(app, client, auth_headers):
    import asyncio
    import aiosqlite

    created = await client.post(
        "/api/v1/feed", headers=auth_headers, json={"title": "并发测试", "summary": "原子性"}
    )
    item_id = created.json()["id"]

    # Concurrent like/dislike updates must always pair event.payload.feed_item with event.payload.changes.
    for _ in range(5):
        r_like, r_dislike = await asyncio.gather(
            client.post(f"/api/v1/feed/{item_id}/feedback", headers=auth_headers, json={"feedback": "like"}),
            client.post(f"/api/v1/feed/{item_id}/feedback", headers=auth_headers, json={"feedback": "dislike"}),
        )
        assert r_like.status_code == 200 and r_dislike.status_code == 200

    events = await app.state.repo.list_events(0)
    updated_events = [e for e in events if e.type == "feed.updated"]
    assert len(updated_events) == 10
    for ev in updated_events:
        assert ev.payload["feed_item"]["feedback"] == ev.payload["changes"]["feedback"]

    # If event insertion fails, the feed_items update must roll back atomically.
    before = await app.state.repo.get_feed_item(item_id)
    async with app.state.repo.db.transaction() as conn:
        await conn.execute(
            "CREATE TRIGGER fail_event_insert BEFORE INSERT ON events "
            "BEGIN SELECT RAISE(ABORT, 'injected event failure'); END;"
        )
    try:
        with pytest.raises(aiosqlite.IntegrityError):
            await app.state.services.set_feed_feedback(item_id, None)
    finally:
        async with app.state.repo.db.transaction() as conn:
            await conn.execute("DROP TRIGGER IF EXISTS fail_event_insert")

    after = await app.state.repo.get_feed_item(item_id)
    assert after["feedback"] == before["feedback"]
    assert after["updated_at"] == before["updated_at"]


@pytest.mark.asyncio
async def test_mcp_tools_default_silent_feed_and_proactive_chat(app):
    from talaria_server.mcp.tools import publish_feed_tool, send_message_tool

    feed = await publish_feed_tool(
        app.state.services,
        title="晨间静默简报",
        summary="3 条重点",
        content_md="详细内容",
        source_tag="cron",
        priority="normal",
    )
    assert feed["id"]
    assert (await app.state.services.repo.list_feed())[0]["title"] == "晨间静默简报"
    assert await app.state.services.repo.unread_feed_count() == 1

    msg = await send_message_tool(
        app.state.services,
        text="CPU 持续高于 92%，请尽快排查",
        notify_level="urgent",
        openui_dsl='root = Card([Title("紧急告警")])',
    )
    assert msg["role"] == "assistant"
    assert msg["source_type"] == "proactive"

    events = await app.state.services.repo.list_events(0)
    assert [e.type for e in events] == ["feed.created", "chat.proactive"]
    assert events[0].notify is None
    assert events[1].notify["level"] == "urgent"
    assert events[1].payload["message_id"] == msg["id"]


@pytest.mark.asyncio
async def test_mcp_tool_registry_and_descriptions(app):
    from pathlib import Path
    import re
    from talaria_server.mcp.tools import publish_feed_tool, send_message_tool

    tools = {t.name: t for t in await app.state.mcp.list_tools()}
    expected_tools = {
        "talaria_send_message",
        "talaria_send_wakeup_message",
        "talaria_publish_feed",
        "talaria_list_feed_feedback",
    }
    assert expected_tools <= set(tools)
    feed_desc = (tools["talaria_publish_feed"].description or "").lower()
    assert "silent" in feed_desc
    assert "talaria_send_message" in feed_desc
    assert "monitor changes" not in feed_desc

    # Ensure hermes-skill/config.example.yaml tools.include stays in sync with registered MCP tools.
    config_example = (
        Path(__file__).resolve().parents[2] / "hermes-skill" / "config.example.yaml"
    ).read_text(encoding="utf-8")
    included = set(re.findall(r"^\s*-\s+(talaria_\w+)\s*$", config_example, flags=re.MULTILINE))
    assert included == set(tools)

    with pytest.raises(ValueError):
        await publish_feed_tool(app.state.services, title="bad", notify_level="bogus")
    with pytest.raises(ValueError):
        await send_message_tool(app.state.services, text="bad", notify_level="bogus")


@pytest.mark.asyncio
async def test_phase1_sqlite_database_migrates_cleanly_to_v1_1_schema(tmp_path):
    import aiosqlite

    from talaria_server.db import Database

    db_path = tmp_path / "legacy_phase1.db"
    async with aiosqlite.connect(db_path) as conn:
        await conn.executescript(
            """
            CREATE TABLE context_segments (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                external_id TEXT NOT NULL UNIQUE,
                title TEXT,
                status TEXT NOT NULL DEFAULT 'active',
                created_at TEXT NOT NULL
            );
            CREATE TABLE messages (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                segment_id INTEGER NOT NULL REFERENCES context_segments(id),
                role TEXT NOT NULL CHECK(role IN ('user','assistant','system')),
                content_md TEXT NOT NULL DEFAULT '',
                openui_dsl TEXT,
                tool_trace_json TEXT NOT NULL DEFAULT '[]',
                quote_ref_json TEXT,
                attachments_json TEXT NOT NULL DEFAULT '[]',
                source_type TEXT NOT NULL DEFAULT 'user',
                created_at TEXT NOT NULL
            );
            CREATE TABLE attachments (
                id TEXT PRIMARY KEY,
                filename TEXT NOT NULL,
                mime_type TEXT NOT NULL DEFAULT 'application/octet-stream',
                size INTEGER NOT NULL DEFAULT 0,
                path TEXT NOT NULL,
                kind TEXT NOT NULL DEFAULT 'file',
                created_at TEXT NOT NULL
            );
            CREATE TABLE feed_items (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                title TEXT NOT NULL,
                summary TEXT NOT NULL DEFAULT '',
                content_md TEXT NOT NULL DEFAULT '',
                openui_dsl TEXT,
                media_json TEXT NOT NULL DEFAULT '[]',
                source_tag TEXT NOT NULL DEFAULT 'agent',
                priority TEXT NOT NULL DEFAULT 'normal',
                is_read INTEGER NOT NULL DEFAULT 0,
                is_starred INTEGER NOT NULL DEFAULT 0,
                is_archived INTEGER NOT NULL DEFAULT 0,
                created_at TEXT NOT NULL,
                updated_at TEXT NOT NULL
            );
            CREATE TABLE goals (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                category TEXT NOT NULL DEFAULT 'custom',
                title TEXT NOT NULL,
                description TEXT NOT NULL DEFAULT '',
                status TEXT NOT NULL DEFAULT 'active',
                progress REAL NOT NULL DEFAULT 0,
                milestones_json TEXT NOT NULL DEFAULT '[]',
                check_in_rule TEXT,
                created_at TEXT NOT NULL,
                updated_at TEXT NOT NULL
            );
            CREATE TABLE ideas (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                origin TEXT NOT NULL DEFAULT 'user',
                title TEXT NOT NULL,
                pitch TEXT NOT NULL DEFAULT '',
                reason TEXT NOT NULL DEFAULT '',
                status TEXT NOT NULL DEFAULT 'new',
                converted_ref TEXT,
                created_at TEXT NOT NULL
            );
            INSERT INTO context_segments(id, external_id, status, created_at)
            VALUES (1, 'seg-1', 'active', '2026-01-01T00:00:00Z');
            INSERT INTO messages(segment_id, role, content_md, created_at)
            VALUES (1, 'user', 'keep me', '2026-01-01T00:00:01Z');
            INSERT INTO attachments(id, filename, path, created_at)
            VALUES ('att-1', 'doc.txt', '/tmp/doc.txt', '2026-01-01T00:00:01Z');
            INSERT INTO feed_items(title, summary, created_at, updated_at)
            VALUES ('old feed', 'old summary', '2026-01-01T00:00:02Z', '2026-01-01T00:00:02Z');
            INSERT INTO goals(id, category, title, description, status, progress, milestones_json, check_in_rule, created_at, updated_at)
            VALUES (1, 'health', '控制体重', '保持运动', 'paused', 0.3, '[]', 'daily', '2026-01-01T00:00:03Z', '2026-01-01T00:00:03Z');
            INSERT INTO goals(id, category, title, description, status, progress, milestones_json, check_in_rule, created_at, updated_at)
            VALUES (4, 'temp', '已删除高水位目标', '', 'active', 0, '[]', NULL, '2026-01-01T00:00:03Z', '2026-01-01T00:00:03Z');
            DELETE FROM goals WHERE id = 4;
            INSERT INTO ideas(origin, title, pitch, reason, status, converted_ref, created_at)
            VALUES ('agent', '做晚餐空间', '记录每晚饮食', '配合目标', 'new', 'space:1', '2026-01-01T00:00:04Z');
            INSERT INTO ideas(origin, title, pitch, reason, status, converted_ref, created_at)
            VALUES ('user', '旧用户随手记', '不应自动执行', '', 'new', NULL, '2026-01-01T00:00:05Z');
            INSERT INTO ideas(origin, title, pitch, reason, status, converted_ref, created_at)
            VALUES ('user', '旧用户proposed', '也不应自动执行', '', 'proposed', NULL, '2026-01-01T00:00:05Z');
            INSERT INTO ideas(origin, title, pitch, reason, status, converted_ref, created_at)
            VALUES ('agent', '已转化点子', '', '', 'converted', 'msg:3', '2026-01-01T00:00:06Z');
            """
        )
        await conn.commit()

    # Verify failed migration rolls back cleanly and releases SQLite lock.
    broken_db = Database(db_path)
    orig_migrate_ideas = broken_db._migrate_ideas

    async def fail_during_migration(conn):
        raise aiosqlite.OperationalError("simulated migration failure")

    broken_db._migrate_ideas = fail_during_migration  # type: ignore[method-assign]
    with pytest.raises(aiosqlite.OperationalError):
        await broken_db.connect()
    assert broken_db._conn is None

    async with aiosqlite.connect(db_path) as probe:
        await probe.execute("BEGIN IMMEDIATE")
        await probe.execute("ROLLBACK")
        tables = {
            r[0]
            for r in await (
                await probe.execute("SELECT name FROM sqlite_master WHERE type='table'")
            ).fetchall()
        }
        assert "goal_logs" not in tables
        assert "goals_v2" not in tables
        feed_cols = {
            r[1] for r in await (await probe.execute("PRAGMA table_info(feed_items)")).fetchall()
        }
        assert "feedback" not in feed_cols

    db = Database(db_path)
    await db.connect()
    try:
        # Existing Phase 1 data remains intact.
        assert (await db.fetchone("SELECT content_md FROM messages"))["content_md"] == "keep me"
        assert (await db.fetchone("SELECT filename FROM attachments WHERE id='att-1'"))["filename"] == "doc.txt"
        old_feed = await db.fetchone("SELECT title, topic, feedback, feedback_updated_at FROM feed_items")
        assert old_feed["title"] == "old feed" and old_feed["topic"] is None
        assert old_feed["feedback"] is None
        assert old_feed["feedback_updated_at"] is None
        feed_cols_after = {row["name"] for row in await db.fetchall("PRAGMA table_info(feed_items)")}
        assert "topic" in feed_cols_after

        # goals schema updated & migrated cleanly, preserving sqlite_sequence high-water mark (4).
        goal_cols = {
            row["name"]: row for row in await db.fetchall("PRAGMA table_info(goals)")
        }
        assert set(goal_cols) == {
            "id",
            "parent_id",
            "category",
            "title",
            "description",
            "status",
            "progress",
            "allow_proactive",
            "created_at",
            "updated_at",
        }
        assert goal_cols["progress"]["notnull"] == 0
        assert goal_cols["allow_proactive"]["notnull"] == 1
        log_cols = {
            row["name"]: row for row in await db.fetchall("PRAGMA table_info(goal_logs)")
        }
        assert "entry_type" in log_cols
        migrated_goal = await db.fetchone("SELECT * FROM goals")
        assert migrated_goal["title"] == "控制体重"
        assert migrated_goal["status"] == "active"

        # Parent-child goal & goal_logs work with foreign keys and CHECK constraints.
        async with db.transaction() as conn:
            cur = await conn.execute(
                "INSERT INTO goals(parent_id, title, status, progress, created_at, updated_at) "
                "VALUES (?, '每周散步三次', 'active', NULL, '2026-01-02T00:00:00Z', '2026-01-02T00:00:00Z')",
                (migrated_goal["id"],),
            )
            child_id = int(cur.lastrowid)
            assert child_id > 4
            await conn.execute(
                "INSERT INTO goal_logs(goal_id, content_md, author, created_at) "
                "VALUES (?, '晚饭后散步 30 分钟', 'user', '2026-01-02T12:00:00Z')",
                (child_id,),
            )

        with pytest.raises(aiosqlite.IntegrityError):
            async with db.transaction() as conn:
                await conn.execute(
                    "INSERT INTO goals(title, status, created_at, updated_at) "
                    "VALUES ('bad', 'paused', '2026-01-02T00:00:00Z', '2026-01-02T00:00:00Z')"
                )

        # ideas schema updated & migrated cleanly with safe legacy status mapping.
        idea_cols = {
            row["name"] for row in await db.fetchall("PRAGMA table_info(ideas)")
        }
        assert idea_cols == {
            "id",
            "title",
            "pitch",
            "reason",
            "action_prompt",
            "status",
            "turn_id",
            "result_ref",
            "expires_at",
            "created_at",
            "updated_at",
        }
        migrated_ideas = {
            row["title"]: dict(row) for row in await db.fetchall("SELECT * FROM ideas")
        }
        assert migrated_ideas["做晚餐空间"]["status"] == "proposed"
        assert migrated_ideas["做晚餐空间"]["result_ref"] == "space:1"
        assert migrated_ideas["旧用户随手记"]["status"] == "dismissed"
        assert migrated_ideas["旧用户proposed"]["status"] == "dismissed"
        assert migrated_ideas["已转化点子"]["status"] == "done"
        assert migrated_ideas["已转化点子"]["result_ref"] == "msg:3"

        with pytest.raises(aiosqlite.IntegrityError):
            async with db.transaction() as conn:
                await conn.execute(
                    "INSERT INTO ideas(title, status, created_at, updated_at) "
                    "VALUES ('bad', 'new', '2026-01-02T00:00:00Z', '2026-01-02T00:00:00Z')"
                )

        assert await db.fetchall("PRAGMA foreign_key_check") == []
    finally:
        await db.close()


@pytest.mark.asyncio
async def test_database_transaction_cancellation_and_ws_disconnect_keep_connection_healthy(app):
    import asyncio
    from contextlib import suppress
    from fastapi import WebSocketDisconnect
    from talaria_server.api.ws import websocket_events

    repo = app.state.repo
    db = repo.db

    # Cancel write transactions right around BEGIN and verify subsequent tasks remain healthy.
    for _ in range(5):
        t_write = asyncio.create_task(repo.create_segment())
        await asyncio.sleep(0)
        t_write.cancel()
        with suppress(asyncio.CancelledError):
            await t_write

        t_read = asyncio.create_task(repo.list_events())
        await asyncio.sleep(0)
        t_read.cancel()
        with suppress(asyncio.CancelledError):
            await t_read

        assert db._owner is None
        assert db.conn.in_transaction is False
        assert (await db.fetchone("SELECT 1 AS ok"))["ok"] == 1
        assert await repo.list_feed() == []
        seg = await repo.create_segment()
        assert seg["id"] > 0

    # Immediate WebSocket disconnect cancels sender task mid-catchup without poisoning DB.
    class ImmediateDisconnectWS:
        def __init__(self, target_app):
            self.app = target_app
            self.headers = {"authorization": "Bearer test-token"}
            self.query_params = {"since": "0"}
            self.closed = False

        async def accept(self):
            return None

        async def send_json(self, data):
            await asyncio.sleep(0.01)

        async def receive_json(self):
            raise WebSocketDisconnect(code=1000)

        async def close(self, code=1000):
            self.closed = True

    await websocket_events(ImmediateDisconnectWS(app))
    assert db._owner is None
    assert db.conn.in_transaction is False
    assert await repo.list_feed() == []
    item = await repo.create_feed_item(title="断连后正常写入")
    assert item["title"] == "断连后正常写入"


@pytest.mark.asyncio
async def test_legacy_starred_feed_items_migrate_to_like_and_preserve_explicit_feedback(tmp_path):
    import aiosqlite

    from talaria_server.db import Database, Repository

    # 1) Legacy Phase 1 DB (no feedback column) with starred & unstarred items.
    db_path = tmp_path / "legacy_starred.db"
    async with aiosqlite.connect(db_path) as conn:
        await conn.executescript(
            """
            CREATE TABLE feed_items (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                title TEXT NOT NULL,
                summary TEXT NOT NULL DEFAULT '',
                content_md TEXT NOT NULL DEFAULT '',
                openui_dsl TEXT,
                media_json TEXT NOT NULL DEFAULT '[]',
                source_tag TEXT NOT NULL DEFAULT 'agent',
                priority TEXT NOT NULL DEFAULT 'normal',
                is_read INTEGER NOT NULL DEFAULT 0,
                is_starred INTEGER NOT NULL DEFAULT 0,
                is_archived INTEGER NOT NULL DEFAULT 0,
                created_at TEXT NOT NULL,
                updated_at TEXT NOT NULL
            );
            INSERT INTO feed_items(id, title, is_starred, created_at, updated_at)
            VALUES (1, '旧版收藏动态', 1, '2026-01-01T00:00:00Z', '2026-01-01T08:00:00Z');
            INSERT INTO feed_items(id, title, is_starred, created_at, updated_at)
            VALUES (2, '旧版普通动态', 0, '2026-01-01T00:00:00Z', '2026-01-01T09:00:00Z');
            """
        )
        await conn.commit()

    db = Database(db_path)
    await db.connect()
    try:
        repo = Repository(db)
        items = {item["id"]: item for item in await repo.list_feed()}
        assert items[1]["is_starred"] is True
        assert items[1]["feedback"] == "like"
        assert items[1]["feedback_updated_at"] == "2026-01-01T08:00:00Z"
        assert items[2]["feedback"] is None

        liked = await repo.list_feed_feedback(feedback="like")
        assert [row["id"] for row in liked] == [1]

        # User explicitly clears like on migrated item; subsequent restart must NOT re-like it.
        cleared = await repo.update_feed_item(1, {"feedback": None})
        assert cleared is not None and cleared["feedback"] is None
    finally:
        await db.close()

    db_reopened = Database(db_path)
    await db_reopened.connect()
    try:
        repo2 = Repository(db_reopened)
        item1 = await repo2.get_feed_item(1)
        assert item1 is not None
        assert item1["is_starred"] is True
        assert item1["feedback"] is None
    finally:
        await db_reopened.close()

    # 2) Pre-backfill DB that already has feedback column & explicit feedback values (user_version=0).
    mixed_path = tmp_path / "mixed_feedback.db"
    async with aiosqlite.connect(mixed_path) as conn:
        await conn.executescript(
            """
            CREATE TABLE feed_items (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                title TEXT NOT NULL,
                summary TEXT NOT NULL DEFAULT '',
                content_md TEXT NOT NULL DEFAULT '',
                openui_dsl TEXT,
                media_json TEXT NOT NULL DEFAULT '[]',
                source_tag TEXT NOT NULL DEFAULT 'agent',
                priority TEXT NOT NULL DEFAULT 'normal',
                is_read INTEGER NOT NULL DEFAULT 0,
                is_starred INTEGER NOT NULL DEFAULT 0,
                feedback TEXT CHECK(feedback IS NULL OR feedback IN ('like','dislike')),
                feedback_updated_at TEXT,
                is_archived INTEGER NOT NULL DEFAULT 0,
                created_at TEXT NOT NULL,
                updated_at TEXT NOT NULL
            );
            INSERT INTO feed_items(id, title, is_starred, feedback, feedback_updated_at, created_at, updated_at)
            VALUES (10, '收藏但已不感兴趣', 1, 'dislike', '2026-02-01T10:00:00Z', '2026-01-01T00:00:00Z', '2026-02-01T10:00:00Z');
            INSERT INTO feed_items(id, title, is_starred, feedback, feedback_updated_at, created_at, updated_at)
            VALUES (11, '收藏且已喜欢', 1, 'like', '2026-02-02T10:00:00Z', '2026-01-01T00:00:00Z', '2026-02-05T10:00:00Z');
            INSERT INTO feed_items(id, title, is_starred, feedback, feedback_updated_at, created_at, updated_at)
            VALUES (12, '仅收藏未反馈', 1, NULL, NULL, '2026-01-01T00:00:00Z', '2026-02-03T10:00:00Z');
            """
        )
        await conn.commit()

    db_mixed = Database(mixed_path)
    await db_mixed.connect()
    try:
        repo_m = Repository(db_mixed)
        it10 = await repo_m.get_feed_item(10)
        it11 = await repo_m.get_feed_item(11)
        it12 = await repo_m.get_feed_item(12)
        assert it10["feedback"] == "dislike"
        assert it10["feedback_updated_at"] == "2026-02-01T10:00:00Z"
        assert it11["feedback"] == "like"
        assert it11["feedback_updated_at"] == "2026-02-02T10:00:00Z"
        assert it12["feedback"] == "like"
        assert it12["feedback_updated_at"] == "2026-02-03T10:00:00Z"
        assert [i["id"] for i in await repo_m.list_feed()] == [12, 11]
    finally:
        await db_mixed.close()


@pytest.mark.asyncio
async def test_serialized_feedback_sequence_ends_disliked_in_feed_and_mcp(app, client, auth_headers):
    from talaria_server.mcp.tools import list_feed_feedback_tool

    created = await client.post(
        "/api/v1/feed", headers=auth_headers, json={"title": "顺序偏好验证", "summary": "摘要"}
    )
    item_id = created.json()["id"]

    # Simulate client-serialized sequence: like -> clear -> dislike.
    assert (
        await client.post(
            f"/api/v1/feed/{item_id}/feedback", headers=auth_headers, json={"feedback": "like"}
        )
    ).status_code == 200
    assert (
        await client.post(
            f"/api/v1/feed/{item_id}/feedback", headers=auth_headers, json={"feedback": None}
        )
    ).status_code == 200
    assert (
        await client.post(
            f"/api/v1/feed/{item_id}/feedback", headers=auth_headers, json={"feedback": "dislike"}
        )
    ).status_code == 200

    feed = (await client.get("/api/v1/feed", headers=auth_headers)).json()
    assert feed["items"] == []
    assert feed["unread_count"] == 0

    mcp_fb = await list_feed_feedback_tool(app.state.services, limit=10)
    assert mcp_fb["count"] == 1
    assert mcp_fb["items"][0]["id"] == item_id
    assert mcp_fb["items"][0]["feedback"] == "dislike"


@pytest.mark.asyncio
async def test_stale_client_seq_late_feedback_cannot_overwrite_confirmed_dislike(
    app, client, auth_headers
):
    from talaria_server.mcp.tools import list_feed_feedback_tool

    created = await client.post(
        "/api/v1/feed", headers=auth_headers, json={"title": "超时迟到保护", "summary": "摘要"}
    )
    item_id = created.json()["id"]
    assert created.json()["feedback_rev"] == 0
    assert "feedback_client_id" not in created.json()
    assert "feedback_client_seq" not in created.json()
    assert "feedback_client_seqs_json" not in created.json()

    # Mismatched client_id / client_seq pairing is rejected with 422.
    assert (
        await client.post(
            f"/api/v1/feed/{item_id}/feedback",
            headers=auth_headers,
            json={"feedback": "like", "client_id": "client-a"},
        )
    ).status_code == 422
    assert (
        await client.post(
            f"/api/v1/feed/{item_id}/feedback",
            headers=auth_headers,
            json={"feedback": "like", "client_seq": 1},
        )
    ).status_code == 422

    # Client's later dislike (seq=2) commits first after earlier like (seq=1) timed out in proxy.
    r_dislike = await client.post(
        f"/api/v1/feed/{item_id}/feedback",
        headers=auth_headers,
        json={
            "feedback": "dislike",
            "expected_feedback_rev": 0,
            "client_id": "client-a",
            "client_seq": 2,
        },
    )
    assert r_dislike.status_code == 200
    assert r_dislike.json()["feedback"] == "dislike"
    assert r_dislike.json()["feedback_rev"] == 1
    events_after_dislike = [
        e for e in await app.state.repo.list_events(0) if e.type == "feed.updated"
    ]
    assert len(events_after_dislike) == 1

    # Stale like (seq=1) and stale unlike (seq=2 duplicate) arrive late -> rejected with 409.
    for stale_body in (
        {
            "feedback": "like",
            "expected_feedback_rev": 0,
            "client_id": "client-a",
            "client_seq": 1,
        },
        {
            "feedback": None,
            "expected_feedback_rev": 0,
            "client_id": "client-a",
            "client_seq": 2,
        },
    ):
        r_late = await client.post(
            f"/api/v1/feed/{item_id}/feedback",
            headers=auth_headers,
            json=stale_body,
        )
        assert r_late.status_code == 409
        body = r_late.json()
        assert body["code"] == "stale_feedback"
        assert body["feed_item"]["feedback"] == "dislike"
        assert body["feed_item"]["feedback_rev"] == 1
        assert body["feed_item"]["is_read"] is True

    # No spurious feed.updated events emitted for rejected stale requests.
    events_after_late = [
        e for e in await app.state.repo.list_events(0) if e.type == "feed.updated"
    ]
    assert len(events_after_late) == 1

    # Feed list stays empty and MCP still reports 'dislike'.
    feed = (await client.get("/api/v1/feed", headers=auth_headers)).json()
    assert feed["items"] == [] and feed["unread_count"] == 0
    mcp_fb = await list_feed_feedback_tool(app.state.services, limit=10)
    assert mcp_fb["count"] == 1 and mcp_fb["items"][0]["feedback"] == "dislike"

    # A different client with up-to-date feedback_rev can still perform a genuine new update.
    r_other = await client.post(
        f"/api/v1/feed/{item_id}/feedback",
        headers=auth_headers,
        json={
            "feedback": "like",
            "expected_feedback_rev": 1,
            "client_id": "client-b",
            "client_seq": 1,
        },
    )
    assert r_other.status_code == 200
    assert r_other.json()["feedback"] == "like"
    assert r_other.json()["feedback_rev"] == 2


@pytest.mark.asyncio
async def test_cross_device_and_reconnect_stale_feedback_cannot_restore_like(
    app, client, auth_headers
):
    from talaria_server.mcp.tools import list_feed_feedback_tool

    # --- Scenario 1a: Device A like(seq=1, rev=0) times out; Device A dislike(seq=2, rev=0)
    # commits; Device B on stale list (rev=0) sends dislike; Device A's late like(seq=1) arrives.
    item1 = (
        await client.post(
            "/api/v1/feed", headers=auth_headers, json={"title": "跨设备竞态1", "summary": "摘要"}
        )
    ).json()
    id1 = item1["id"]
    assert item1["feedback_rev"] == 0

    r_a2 = await client.post(
        f"/api/v1/feed/{id1}/feedback",
        headers=auth_headers,
        json={
            "feedback": "dislike",
            "expected_feedback_rev": 0,
            "client_id": "device-a",
            "client_seq": 2,
        },
    )
    assert r_a2.status_code == 200
    assert r_a2.json()["feedback"] == "dislike"
    assert r_a2.json()["feedback_rev"] == 1

    # Device B on stale list (rev=0) sends dislike -> 409 returning already-disliked item (no event).
    r_b_stale = await client.post(
        f"/api/v1/feed/{id1}/feedback",
        headers=auth_headers,
        json={
            "feedback": "dislike",
            "expected_feedback_rev": 0,
            "client_id": "device-b",
            "client_seq": 1,
        },
    )
    assert r_b_stale.status_code == 409
    assert r_b_stale.json()["feed_item"]["feedback"] == "dislike"
    assert r_b_stale.json()["feed_item"]["feedback_rev"] == 1

    # Also test Device B succeeding with rev=1 (or legacy unversioned client-b dislike) before A's seq=1 arrives.
    r_b_ok = await client.post(
        f"/api/v1/feed/{id1}/feedback",
        headers=auth_headers,
        json={
            "feedback": "dislike",
            "client_id": "device-b",
            "client_seq": 2,
        },
    )
    assert r_b_ok.status_code == 200
    assert r_b_ok.json()["feedback"] == "dislike"
    assert r_b_ok.json()["feedback_rev"] == 2

    events_before_late_1 = [
        e for e in await app.state.repo.list_events(0)
        if e.type == "feed.updated" and e.payload.get("feed_item_id") == id1
    ]
    assert len(events_before_late_1) == 2

    # Device A's delayed seq=1 arrives BOTH with expected_feedback_rev=0 AND without expected_feedback_rev:
    # both must be rejected with 409 and emit no feed.updated event.
    for late_payload in (
        {
            "feedback": "like",
            "expected_feedback_rev": 0,
            "client_id": "device-a",
            "client_seq": 1,
        },
        {
            "feedback": "like",
            "client_id": "device-a",
            "client_seq": 1,
        },
    ):
        r_late = await client.post(
            f"/api/v1/feed/{id1}/feedback",
            headers=auth_headers,
            json=late_payload,
        )
        assert r_late.status_code == 409
        assert r_late.json()["feed_item"]["feedback"] == "dislike"
        assert r_late.json()["feed_item"]["feedback_rev"] == 2

    events_after_late_1 = [
        e for e in await app.state.repo.list_events(0)
        if e.type == "feed.updated" and e.payload.get("feed_item_id") == id1
    ]
    assert len(events_after_late_1) == 2

    # --- Scenario 2: Device A session A1 sends like(rev=0) and stalls; A reconnects/restarts
    # with brand-new session A2 and submits dislike(rev=0); old session A1's like arrives late.
    item2 = (
        await client.post(
            "/api/v1/feed", headers=auth_headers, json={"title": "跨会话重连竞态2", "summary": "摘要"}
        )
    ).json()
    id2 = item2["id"]
    assert item2["feedback_rev"] == 0

    r_new_session = await client.post(
        f"/api/v1/feed/{id2}/feedback",
        headers=auth_headers,
        json={
            "feedback": "dislike",
            "expected_feedback_rev": 0,
            "client_id": "session-a2",
            "client_seq": 1,
        },
    )
    assert r_new_session.status_code == 200
    assert r_new_session.json()["feedback"] == "dislike"
    assert r_new_session.json()["feedback_rev"] == 1

    events_before_late_2 = [
        e for e in await app.state.repo.list_events(0)
        if e.type == "feed.updated" and e.payload.get("feed_item_id") == id2
    ]
    assert len(events_before_late_2) == 1

    # Old session A1's delayed like arrives -> rejected with 409 despite different client_id.
    r_old_session_late = await client.post(
        f"/api/v1/feed/{id2}/feedback",
        headers=auth_headers,
        json={
            "feedback": "like",
            "expected_feedback_rev": 0,
            "client_id": "session-a1",
            "client_seq": 1,
        },
    )
    assert r_old_session_late.status_code == 409
    assert r_old_session_late.json()["feed_item"]["feedback"] == "dislike"
    assert r_old_session_late.json()["feed_item"]["feedback_rev"] == 1

    events_after_late_2 = [
        e for e in await app.state.repo.list_events(0)
        if e.type == "feed.updated" and e.payload.get("feed_item_id") == id2
    ]
    assert len(events_after_late_2) == 1

    # Both items remain hidden from default feed list and MCP reports dislike for both.
    feed = (await client.get("/api/v1/feed", headers=auth_headers)).json()
    assert feed["items"] == []
    assert feed["unread_count"] == 0

    mcp_fb = await list_feed_feedback_tool(app.state.services, limit=10)
    by_id = {row["id"]: row["feedback"] for row in mcp_fb["items"]}
    assert by_id == {id1: "dislike", id2: "dislike"}


@pytest.mark.asyncio
async def test_feedback_rev_preserves_timeout_retry_read_concurrency_and_db_migration(
    app, client, auth_headers, tmp_path
):
    import aiosqlite

    from talaria_server.db import Database, Repository

    # 1) Read mark does NOT bump feedback_rev, so concurrent feedback write still matches rev=0.
    item = (
        await client.post(
            "/api/v1/feed", headers=auth_headers, json={"title": "重试与并发已读", "summary": "摘要"}
        )
    ).json()
    item_id = item["id"]
    r_read = await client.post(f"/api/v1/feed/{item_id}/read", headers=auth_headers)
    assert r_read.status_code == 200
    assert r_read.json()["feedback_rev"] == 0

    # 2) Session A sends like(rev=0, seq=1); server commits it (rev=1), simulate response timeout.
    r_like_committed = await client.post(
        f"/api/v1/feed/{item_id}/feedback",
        headers=auth_headers,
        json={
            "feedback": "like",
            "expected_feedback_rev": 0,
            "client_id": "session-retry",
            "client_seq": 1,
        },
    )
    assert r_like_committed.status_code == 200
    assert r_like_committed.json()["feedback_rev"] == 1

    # Session A timed out on response (still believes rev=0) and clicks dislike(seq=2) -> allowed!
    r_retry_dislike = await client.post(
        f"/api/v1/feed/{item_id}/feedback",
        headers=auth_headers,
        json={
            "feedback": "dislike",
            "expected_feedback_rev": 0,
            "client_id": "session-retry",
            "client_seq": 2,
        },
    )
    assert r_retry_dislike.status_code == 200
    assert r_retry_dislike.json()["feedback"] == "dislike"
    assert r_retry_dislike.json()["feedback_rev"] == 2

    # 3) Genuine new operation from Device B after refreshing to rev=2 succeeds (rev=3).
    r_b_new = await client.post(
        f"/api/v1/feed/{item_id}/feedback",
        headers=auth_headers,
        json={
            "feedback": "like",
            "expected_feedback_rev": 2,
            "client_id": "device-b",
            "client_seq": 1,
        },
    )
    assert r_b_new.status_code == 200
    assert r_b_new.json()["feedback"] == "like"
    assert r_b_new.json()["feedback_rev"] == 3

    # 4) Once Device B moved rev to 3, session-retry with stale rev=0 and seq=3 MUST be rejected.
    r_stale_after_b = await client.post(
        f"/api/v1/feed/{item_id}/feedback",
        headers=auth_headers,
        json={
            "feedback": "dislike",
            "expected_feedback_rev": 0,
            "client_id": "session-retry",
            "client_seq": 3,
        },
    )
    assert r_stale_after_b.status_code == 409
    assert r_stale_after_b.json()["feed_item"]["feedback"] == "like"
    assert r_stale_after_b.json()["feed_item"]["feedback_rev"] == 3

    # 5) Upgrading a DB that had feedback_client_id/seq without feedback_rev or client_seqs_json
    # backfills feedback_rev=1 for existing feedback and preserves per-client high-water mark.
    legacy_path = tmp_path / "pre_rev.db"
    async with aiosqlite.connect(legacy_path) as conn:
        await conn.executescript(
            """
            PRAGMA user_version = 1;
            CREATE TABLE feed_items (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                title TEXT NOT NULL,
                summary TEXT NOT NULL DEFAULT '',
                content_md TEXT NOT NULL DEFAULT '',
                openui_dsl TEXT,
                media_json TEXT NOT NULL DEFAULT '[]',
                source_tag TEXT NOT NULL DEFAULT 'agent',
                priority TEXT NOT NULL DEFAULT 'normal',
                is_read INTEGER NOT NULL DEFAULT 0,
                is_starred INTEGER NOT NULL DEFAULT 0,
                feedback TEXT CHECK(feedback IS NULL OR feedback IN ('like','dislike')),
                feedback_updated_at TEXT,
                feedback_client_id TEXT,
                feedback_client_seq INTEGER,
                is_archived INTEGER NOT NULL DEFAULT 0,
                created_at TEXT NOT NULL,
                updated_at TEXT NOT NULL
            );
            INSERT INTO feed_items(
                id, title, feedback, feedback_updated_at, feedback_client_id, feedback_client_seq,
                created_at, updated_at
            ) VALUES (
                1, '已反馈旧记录', 'dislike', '2026-03-01T00:00:00Z', 'old-client-a', 5,
                '2026-03-01T00:00:00Z', '2026-03-01T00:00:00Z'
            );
            INSERT INTO feed_items(id, title, created_at, updated_at)
            VALUES (2, '未反馈旧记录', '2026-03-01T00:00:00Z', '2026-03-01T00:00:00Z');
            """
        )
        await conn.commit()

    db = Database(legacy_path)
    await db.connect()
    try:
        repo = Repository(db)
        row1 = await repo.get_feed_item(1)
        row2 = await repo.get_feed_item(2)
        assert row1["feedback_rev"] == 1
        assert row2["feedback_rev"] == 0

        # Another client writes dislike without rev, then old-client-a seq=4 arrives late -> still stale!
        _, applied_b, stale_b = await repo.update_feed_item_checked(
            1, {"feedback": "dislike"}, client_id="old-client-b", client_seq=1
        )
        assert applied_b is True and stale_b is False
        _, applied_late, stale_late = await repo.update_feed_item_checked(
            1, {"feedback": "like"}, client_id="old-client-a", client_seq=4
        )
        assert applied_late is False and stale_late is True
        assert (await repo.get_feed_item(1))["feedback"] == "dislike"
    finally:
        await db.close()


@pytest.mark.asyncio
async def test_mcp_endpoint_requires_bearer_token(client, auth_headers):
    r = await client.post(
        "/mcp",
        json={"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {}},
        headers={"Accept": "application/json, text/event-stream"},
    )
    assert r.status_code == 401
