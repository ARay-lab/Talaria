from __future__ import annotations

import asyncio
from datetime import datetime, timedelta, timezone
from zoneinfo import ZoneInfo

import aiosqlite
import pytest

from talaria_server.db import Database, Repository
from talaria_server.goal_context import format_goal_index
from talaria_server.hermes.client import HermesClient, HermesEvent
from talaria_server.mcp.tools import (
    append_goal_log_tool,
    get_goal_tool,
    list_goals_tool,
    upsert_goal_tool,
)
from talaria_server.wakeup import build_wakeup_prompt

SHANGHAI = ZoneInfo("Asia/Shanghai")


async def _wait_turn(services, turn_id: int) -> None:
    async for _ in services.chat.stream(turn_id):
        pass
    for _ in range(200):
        active = services.chat._active.get(turn_id)
        if active is None:
            return
        await asyncio.sleep(0.01)
    raise AssertionError("turn did not finish")


@pytest.mark.asyncio
async def test_goals_crud_hierarchy_aggregation_logs_and_events(app, client, auth_headers):
    created = await client.post(
        "/api/v1/goals",
        headers=auth_headers,
        json={
            "title": " 长期保持健康 ",
            "description": "**初心**：精力稳定\n当前路径：规律作息",
            "allow_proactive": True,
            "progress": 0.3,
        },
    )
    assert created.status_code == 201
    goal = created.json()
    goal_id = goal["id"]
    assert goal["title"] == "长期保持健康"
    assert goal["parent_id"] is None
    assert goal["status"] == "active"
    assert goal["allow_proactive"] is True
    assert goal["progress"] == 0.3

    sub = await client.post(
        "/api/v1/goals",
        headers=auth_headers,
        json={"title": "每天散步", "parent_id": goal_id},
    )
    assert sub.status_code == 201
    sub_id = sub.json()["id"]
    assert sub.json()["parent_id"] == goal_id
    assert sub.json()["allow_proactive"] is True

    # Max two levels: no subgoal under a subgoal.
    nested = await client.post(
        "/api/v1/goals",
        headers=auth_headers,
        json={"title": "再拆一层", "parent_id": sub_id},
    )
    assert nested.status_code == 422
    assert "两层" in nested.json()["detail"]

    missing_parent = await client.post(
        "/api/v1/goals",
        headers=auth_headers,
        json={"title": "孤儿", "parent_id": 999999},
    )
    assert missing_parent.status_code == 404
    assert (
        await client.post("/api/v1/goals", headers=auth_headers, json={"title": "  "})
    ).status_code == 422

    listing = await client.get("/api/v1/goals?status=active", headers=auth_headers)
    assert listing.status_code == 200
    body = listing.json()
    assert body["active_count"] == 1
    assert body["count"] == 1
    item = body["items"][0]
    assert item["id"] == goal_id
    assert [s["id"] for s in item["subgoals"]] == [sub_id]
    assert item["log_count"] == 0
    assert item["latest_log"] is None
    assert item["last_activity_at"]

    # Logs on the parent and child aggregate into one reverse-chronological timeline.
    log1 = await client.post(
        f"/api/v1/goals/{goal_id}/logs",
        headers=auth_headers,
        json={"content_md": "重新想了下，早睡比跑步更优先", "entry_type": "adjustment"},
    )
    assert log1.status_code == 201
    assert log1.json()["author"] == "user"
    assert log1.json()["entry_type"] == "adjustment"
    assert log1.json()["subgoal_title"] is None

    log2 = await client.post(
        f"/api/v1/goals/{sub_id}/logs",
        headers=auth_headers,
        json={"content_md": "晚饭后走了 30 分钟", "entry_type": "milestone"},
    )
    assert log2.status_code == 201
    assert log2.json()["subgoal_title"] == "每天散步"

    log3 = await client.post(
        f"/api/v1/goals/{goal_id}/logs",
        headers=auth_headers,
        json={"content_md": "这周复盘：入睡时间提前了", "entry_type": "review"},
    )
    assert log3.status_code == 201
    log3_id = log3.json()["id"]

    listing = (await client.get("/api/v1/goals?status=active", headers=auth_headers)).json()
    card = listing["items"][0]
    assert card["log_count"] == 3
    assert card["latest_log"]["id"] == log3_id
    assert card["latest_log"]["content_md"].startswith("这周复盘")

    detail = await client.get(f"/api/v1/goals/{goal_id}?limit=2", headers=auth_headers)
    assert detail.status_code == 200
    data = detail.json()
    assert data["id"] == goal_id
    assert data["log_count"] == 3
    assert data["latest_log"] == card["latest_log"]
    assert data["has_more"] is True
    assert [entry["id"] for entry in data["logs"]] == [log3_id, log2.json()["id"]]
    assert data["logs"][0]["subgoal_title"] is None
    assert data["logs"][1]["subgoal_title"] == "每天散步"

    page2 = await client.get(
        f"/api/v1/goals/{goal_id}?limit=2&before_id={data['logs'][-1]['id']}",
        headers=auth_headers,
    )
    page2_data = page2.json()
    assert page2_data["has_more"] is False
    assert page2_data["latest_log"] == card["latest_log"]
    assert [entry["id"] for entry in page2_data["logs"]] == [log1.json()["id"]]

    # Subgoal detail shows only its own logs.
    sub_detail = (
        await client.get(f"/api/v1/goals/{sub_id}", headers=auth_headers)
    ).json()
    assert [entry["id"] for entry in sub_detail["logs"]] == [log2.json()["id"]]
    assert sub_detail["subgoals"] == []

    patched = await client.patch(
        f"/api/v1/goals/{goal_id}",
        headers=auth_headers,
        json={
            "description": "初心不变，路径改为规律作息",
            "allow_proactive": False,
            "progress": None,
        },
    )
    assert patched.status_code == 200
    assert patched.json()["description"] == "初心不变，路径改为规律作息"
    assert patched.json()["allow_proactive"] is False
    assert patched.json()["progress"] is None

    # Legacy 'completed' input is accepted and normalized to 'archived'.
    patched_sub = await client.patch(
        f"/api/v1/goals/{sub_id}",
        headers=auth_headers,
        json={"status": "completed", "title": "每天散步 30 分钟"},
    )
    assert patched_sub.status_code == 200
    assert patched_sub.json()["status"] == "archived"

    edited_log = await client.patch(
        f"/api/v1/goals/{goal_id}/logs/{log1.json()['id']}",
        headers=auth_headers,
        json={"content_md": "修正：早睡优先，散步辅助", "entry_type": "note"},
    )
    assert edited_log.status_code == 200
    assert edited_log.json()["content_md"] == "修正：早睡优先，散步辅助"
    assert edited_log.json()["entry_type"] == "note"

    assert (
        await client.delete(
            f"/api/v1/goals/{goal_id}/logs/{log3_id}", headers=auth_headers
        )
    ).status_code == 200
    detail_after = (
        await client.get(f"/api/v1/goals/{goal_id}", headers=auth_headers)
    ).json()
    assert detail_after["log_count"] == 2
    assert all(entry["id"] != log3_id for entry in detail_after["logs"])
    assert (
        await client.delete(
            f"/api/v1/goals/{goal_id}/logs/{log3_id}", headers=auth_headers
        )
    ).status_code == 404

    # Archived filter, legacy completed alias, active_count and archived_count.
    archived = await client.get("/api/v1/goals?status=archived", headers=auth_headers)
    assert archived.json()["items"] == []
    assert archived.json()["active_count"] == 1
    assert archived.json()["archived_count"] == 0
    await client.patch(
        f"/api/v1/goals/{goal_id}",
        headers=auth_headers,
        json={"status": "completed"},
    )
    archived = (
        await client.get("/api/v1/goals?status=archived", headers=auth_headers)
    ).json()
    assert [g["id"] for g in archived["items"]] == [goal_id]
    assert archived["active_count"] == 0
    assert archived["archived_count"] == 1
    completed_alias = (
        await client.get("/api/v1/goals?status=completed", headers=auth_headers)
    ).json()
    assert [g["id"] for g in completed_alias["items"]] == [goal_id]
    all_goals = (await client.get("/api/v1/goals?status=all", headers=auth_headers)).json()
    assert (
        all_goals["active_count"] == 0
        and all_goals["archived_count"] == 1
        and all_goals["count"] == 1
    )
    assert (
        await client.get("/api/v1/goals?status=bogus", headers=auth_headers)
    ).status_code == 422

    # Events are silent and cover goal + log mutations.
    events = (await client.get("/api/v1/events?since=0", headers=auth_headers)).json()[
        "events"
    ]
    goal_events = [event for event in events if event["type"].startswith("goal.")]
    types = {event["type"] for event in goal_events}
    assert {
        "goal.created",
        "goal.updated",
        "goal.log_created",
        "goal.log_updated",
        "goal.log_deleted",
    } <= types
    assert all(event["notify"] is None for event in goal_events)

    # Deleting the top-level goal cascade-deletes subgoals and all logs atomically.
    deleted = await client.delete(f"/api/v1/goals/{goal_id}", headers=auth_headers)
    assert deleted.status_code == 200
    deleted_body = deleted.json()
    assert deleted_body["deleted"] is True
    assert set(deleted_body["deleted_goal_ids"]) == {goal_id, sub_id}
    assert (
        await client.get(f"/api/v1/goals/{goal_id}", headers=auth_headers)
    ).status_code == 404
    assert (
        await client.get(f"/api/v1/goals/{sub_id}", headers=auth_headers)
    ).status_code == 404
    orphan_logs = await app.state.repo.db.fetchone(
        "SELECT COUNT(*) AS n FROM goal_logs WHERE goal_id IN (?, ?)", (goal_id, sub_id)
    )
    assert orphan_logs["n"] == 0
    assert (
        await client.get(f"/api/v1/goals/{goal_id}", headers=auth_headers)
    ).status_code == 404
    events_after_delete = (
        await client.get("/api/v1/events?since=0", headers=auth_headers)
    ).json()["events"]
    deleted_events = [
        event for event in events_after_delete if event["type"] == "goal.deleted"
    ]
    assert deleted_events and deleted_events[-1]["notify"] is None
    assert set(deleted_events[-1]["payload"]["deleted_goal_ids"]) == {goal_id, sub_id}


@pytest.mark.asyncio
async def test_pre_phase2_goal_tables_migrate_idempotently(tmp_path):
    db_path = tmp_path / "pre_phase2.db"
    async with aiosqlite.connect(db_path) as conn:
        await conn.executescript(
            """
            CREATE TABLE goals (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                parent_id INTEGER REFERENCES goals(id) ON DELETE SET NULL,
                category TEXT NOT NULL DEFAULT 'custom',
                title TEXT NOT NULL,
                description TEXT NOT NULL DEFAULT '',
                status TEXT NOT NULL DEFAULT 'active' CHECK(status IN ('active','completed')),
                progress REAL,
                created_at TEXT NOT NULL,
                updated_at TEXT NOT NULL
            );
            CREATE TABLE goal_logs (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                goal_id INTEGER NOT NULL REFERENCES goals(id) ON DELETE CASCADE,
                content_md TEXT NOT NULL DEFAULT '',
                author TEXT NOT NULL DEFAULT 'user' CHECK(author IN ('user','agent')),
                created_at TEXT NOT NULL
            );
            INSERT INTO goals(id, title, description, status, created_at, updated_at)
            VALUES (7, '旧目标', '旧描述', 'active', '2026-01-01T00:00:00Z', '2026-01-01T00:00:00Z');
            INSERT INTO goal_logs(goal_id, content_md, author, created_at)
            VALUES (7, '旧动态', 'user', '2026-01-02T00:00:00Z');
            """
        )
        await conn.commit()

    for _ in range(2):
        db = Database(db_path)
        await db.connect()
        try:
            repo = Repository(db)
            goal = await repo.get_goal(7)
            assert goal is not None
            assert goal["allow_proactive"] is True
            log = (await repo.list_goal_logs([7]))[0]
            assert log["entry_type"] == "note"
            assert log["content_md"] == "旧动态"

            cols = {row["name"] for row in await db.fetchall("PRAGMA table_info(goals)")}
            assert "allow_proactive" in cols
            log_cols = {
                row["name"] for row in await db.fetchall("PRAGMA table_info(goal_logs)")
            }
            assert "entry_type" in log_cols
            assert await db.fetchall("PRAGMA foreign_key_check") == []
        finally:
            await db.close()


@pytest.mark.asyncio
async def test_goal_mcp_tools_cover_crud_logs_and_validation(app):
    services = app.state.services
    tools = {tool.name for tool in await app.state.mcp.list_tools()}
    assert {
        "talaria_list_goals",
        "talaria_get_goal",
        "talaria_upsert_goal",
        "talaria_append_goal_log",
    } <= tools

    created = await upsert_goal_tool(
        services,
        title="学会弹吉他",
        description="初心：享受音乐",
        status="active",
        allow_proactive=True,
    )
    assert created["created"] is True
    goal_id = created["id"]

    step = await upsert_goal_tool(
        services, parent_id=goal_id, title="每天练 10 分钟和弦"
    )
    assert step["created"] is True
    assert step["parent_id"] == goal_id

    with pytest.raises(ValueError):
        await upsert_goal_tool(services, parent_id=step["id"], title="第三层")

    logged = await append_goal_log_tool(
        services,
        goal_id=goal_id,
        content_md="今天完成了 C 和弦转换练习",
        entry_type="milestone",
    )
    assert logged["author"] == "agent"
    assert logged["entry_type"] == "milestone"

    listed = await list_goals_tool(
        services, status="active", include_subgoals=True, recent_logs_per_goal=2
    )
    assert listed["count"] == 1
    entry = listed["items"][0]
    assert entry["title"] == "学会弹吉他"
    assert entry["allow_proactive"] is True
    assert entry["days_since_activity"] == 0
    assert [s["title"] for s in entry["subgoals"]] == ["每天练 10 分钟和弦"]
    assert [log["id"] for log in entry["recent_logs"]] == [logged["id"]]

    detail = await get_goal_tool(services, goal_id=goal_id, log_limit=5)
    assert detail["title"] == "学会弹吉他"
    assert [log["id"] for log in detail["logs"]] == [logged["id"]]
    assert "days_since_activity" in detail

    updated = await upsert_goal_tool(
        services,
        goal_id=goal_id,
        description="路径调整：先练节奏",
        allow_proactive=False,
    )
    assert updated["created"] is False
    assert updated["description"] == "路径调整：先练节奏"
    assert updated["allow_proactive"] is False

    completed = await upsert_goal_tool(services, goal_id=goal_id, status="completed")
    assert completed["status"] == "archived"
    active = await list_goals_tool(services)
    assert active["items"] == []
    archived_list = await list_goals_tool(services, status="archived")
    assert [g["id"] for g in archived_list["items"]] == [goal_id]
    legacy_completed_list = await list_goals_tool(services, status="completed")
    assert [g["id"] for g in legacy_completed_list["items"]] == [goal_id]
    all_list = await list_goals_tool(services, status="all", include_subgoals=False)
    assert all_list["count"] == 1
    assert all_list["archived_count"] == 1
    assert all_list["items"][0]["subgoals"] == []

    with pytest.raises(ValueError):
        await list_goals_tool(services, status="bogus")
    with pytest.raises(ValueError):
        await append_goal_log_tool(services, goal_id=goal_id, content_md="   ")
    with pytest.raises(ValueError):
        await upsert_goal_tool(services)


@pytest.mark.asyncio
async def test_chat_goal_index_injected_incrementally_and_bounded(app, client, auth_headers):
    services = app.state.services

    class RecordingHermes:
        def __init__(self):
            self.calls: list[dict] = []

        async def stream_turn(self, text, **kwargs):
            self.calls.append({"text": text, **kwargs})
            yield HermesEvent(kind="completed", text="好的", response_id="r-goal")

        async def close(self):
            pass

    fake = RecordingHermes()
    services.hermes = fake

    goal = await services.create_goal(title="保持阅读", description="每天读一点")
    await services.create_goal(title="睡前读 10 页", parent_id=goal["id"])
    await services.add_goal_log(goal["id"], content_md="读完第一章", author="user")

    async def submit(text: str):
        response = await client.post(
            "/api/v1/turns", headers=auth_headers, json={"text": text}
        )
        assert response.status_code == 202
        await _wait_turn(services, response.json()["turn_id"])

    await submit("最近读书有点慢")
    first = fake.calls[0]
    assert first["goal_index"] is not None
    assert len(first["goal_index"]) <= 600
    assert f"#{goal['id']}" in first["goal_index"]
    assert "保持阅读" in first["goal_index"]
    assert "睡前读 10 页" in first["goal_index"]
    assert "更新:" in first["goal_index"]

    # No goal change -> no repeat injection in the same segment.
    await submit("嗯，今晚继续读")
    assert fake.calls[1]["goal_index"] is None

    # Goal mutation triggers one more injection on the next turn only.
    await services.update_goal(goal["id"], {"description": "改为睡前读 5 页"})
    await submit("调整一下")
    assert fake.calls[2]["goal_index"] is not None
    await submit("好的")
    assert fake.calls[3]["goal_index"] is None

    # Adding a log is also a goal change.
    await services.add_goal_log(goal["id"], content_md="今晚读了 5 页", author="user")
    await submit("记录一下")
    assert fake.calls[4]["goal_index"] is not None

    # New conversation segment gets a fresh injection even without changes.
    await services.repo.create_segment()
    await submit("新段落第一条")
    assert fake.calls[5]["goal_index"] is not None

    # Long goal lists stay strictly within 600 chars.
    for index in range(30):
        await services.create_goal(
            title=f"一个非常非常长的目标标题用来测试严格字符上限 {index}",
            parent_id=None,
        )
    overview = await services.goal_overview(
        status="active", include_subgoals=True, recent_logs_per_goal=0
    )
    bounded = format_goal_index(overview)
    assert 0 < len(bounded) <= 600


@pytest.mark.asyncio
async def test_hermes_client_formats_goal_quote_and_goal_index(settings):
    client = HermesClient(settings)
    try:
        rendered = client._build_input(
            "我该继续吗",
            {"goal_id": 12, "title": "长期健康", "content_md": "当前路径：早睡"},
            None,
            goal_index="[活跃目标索引]\n#12 长期健康｜暂无小步子｜更新: 2026-12-30",
        )
        assert isinstance(rendered, str)
        assert "[引用目标上下文: #12 长期健康]" in rendered
        assert "当前路径：早睡" in rendered
        assert "[活跃目标索引]" in rendered
        assert "我该继续吗" in rendered
    finally:
        await client.close()


async def _configure_wakeup(services, **overrides):
    config = {
        "enabled": True,
        "timezone": "Asia/Shanghai",
        "quiet_start": "00:00",
        "quiet_end": "00:00",
        "max_wakeups_per_day": 4,
        "max_messages_per_day": 4,
        "cooldown_hours": 0.5,
        "probability": 0.2,
        "recent_chat_grace_minutes": 0,
        "custom_prompt": "",
    }
    config.update(overrides)
    return await services.wakeup.update_config(config)


@pytest.mark.asyncio
async def test_wakeup_goal_context_filters_allow_proactive_and_is_gentle(app):
    services = app.state.services
    now = datetime(2026, 12, 29, 4, 0, tzinfo=timezone.utc)
    calls: list[str] = []

    class FakeHermes:
        async def wakeup_turn(self, prompt: str, *, conversation: str, session_key: str, instructions=None):
            calls.append(prompt)
            return '{"action":"silent"}'

        async def close(self):
            pass

    services.wakeup.clock = lambda: now
    services.wakeup.rng = lambda: 0.0
    services.wakeup.hermes = FakeHermes()
    await _configure_wakeup(services)

    active = await services.create_goal(
        title="早睡计划", description="11 点前睡", allow_proactive=True
    )
    await services.create_goal(title="睡前放下手机", parent_id=active["id"])
    await services.add_goal_log(
        active["id"], content_md="昨晚 11 点前睡着了", author="user"
    )
    muted_child = await services.create_goal(
        title="静音小步子", parent_id=active["id"], allow_proactive=False
    )
    await services.add_goal_log(muted_child["id"], content_md="静音动态")
    muted = await services.create_goal(
        title="静音跟进目标", allow_proactive=False
    )
    await services.add_goal_log(muted["id"], content_md="不应出现", author="user")
    completed = await services.create_goal(title="已完成目标")
    await services.update_goal(completed["id"], {"status": "completed"})

    log = await services.wakeup.check_and_wake()
    assert log["triggered"] is True
    assert len(calls) == 1
    prompt = calls[0]
    assert "待跟进目标近况" in prompt
    assert "早睡计划" in prompt
    assert "睡前放下手机" in prompt
    assert "昨晚 11 点前睡着了" in prompt
    assert "天前" in prompt
    assert "温和" in prompt and "机械" in prompt
    assert "静音小步子" not in prompt
    assert "静音动态" not in prompt
    assert "静音跟进目标" not in prompt
    assert "不应出现" not in prompt
    assert "已完成目标" not in prompt

    # Existing quiet-hours/daily-cap behavior stays independent; no separate engine.
    await _configure_wakeup(services, quiet_start="11:00", quiet_end="13:00")
    assert (await services.wakeup.check_and_wake())["outcome"] == "skipped_quiet_hours"


def test_build_wakeup_prompt_with_goal_context_is_optional_and_before_custom():
    local = datetime(2026, 12, 29, 12, 0, tzinfo=SHANGHAI)
    plain = build_wakeup_prompt(local)
    assert "待跟进目标近况" not in plain
    with_goals = build_wakeup_prompt(
        local, "顺便看看天气", goals_context="- #1 早睡计划｜小步子: 放下手机｜最近动态（1 天前）: 11 点睡"
    )
    assert "待跟进目标近况" in with_goals
    assert "早睡计划" in with_goals
    assert "温和" in with_goals
    assert with_goals.rstrip().endswith("补充指引：\n顺便看看天气")


@pytest.mark.asyncio
async def test_failed_turn_retries_goal_index_until_success(app, client, auth_headers):
    services = app.state.services
    await services.create_goal(title="保持阅读")
    indices = []

    class FlakyHermes:
        async def stream_turn(self, text, **kwargs):
            indices.append(kwargs["goal_index"])
            if len(indices) == 1:
                raise ConnectionError("offline")
            yield HermesEvent(kind="completed", text="好的", response_id="r-ok")

        async def close(self):
            pass

    services.hermes = FlakyHermes()
    for text in ("第一次", "重试", "继续"):
        response = await client.post("/api/v1/turns", headers=auth_headers, json={"text": text})
        assert response.status_code == 202
        await _wait_turn(services, response.json()["turn_id"])

    assert "保持阅读" in indices[0]
    assert indices == [indices[0], indices[0], None]


@pytest.mark.asyncio
async def test_legacy_completed_goals_migrate_to_archived_preserving_sequence_and_fks(tmp_path):
    db_path = tmp_path / "legacy_completed.db"
    async with aiosqlite.connect(db_path) as conn:
        await conn.executescript(
            """
            CREATE TABLE goals (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                parent_id INTEGER REFERENCES goals(id) ON DELETE SET NULL,
                category TEXT NOT NULL DEFAULT 'custom',
                title TEXT NOT NULL,
                description TEXT NOT NULL DEFAULT '',
                status TEXT NOT NULL DEFAULT 'active' CHECK(status IN ('active','completed')),
                progress REAL,
                allow_proactive INTEGER NOT NULL DEFAULT 1,
                created_at TEXT NOT NULL,
                updated_at TEXT NOT NULL
            );
            CREATE TABLE goal_logs (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                goal_id INTEGER NOT NULL REFERENCES goals(id) ON DELETE CASCADE,
                content_md TEXT NOT NULL DEFAULT '',
                author TEXT NOT NULL DEFAULT 'user' CHECK(author IN ('user','agent')),
                entry_type TEXT NOT NULL DEFAULT 'note' CHECK(entry_type IN ('note','milestone','adjustment','review')),
                created_at TEXT NOT NULL
            );
            INSERT INTO goals(id, parent_id, category, title, description, status, progress, allow_proactive, created_at, updated_at)
            VALUES (1, NULL, 'custom', '旧活跃目标', '', 'active', NULL, 1, '2026-01-01T00:00:00Z', '2026-01-01T00:00:00Z');
            INSERT INTO goals(id, parent_id, category, title, description, status, progress, allow_proactive, created_at, updated_at)
            VALUES (2, 1, 'custom', '旧已完成子目标', '', 'completed', 0.5, 1, '2026-01-01T00:00:00Z', '2026-01-02T00:00:00Z');
            INSERT INTO goals(id, parent_id, category, title, description, status, progress, allow_proactive, created_at, updated_at)
            VALUES (6, NULL, 'custom', '已删除高水位', '', 'active', NULL, 1, '2026-01-01T00:00:00Z', '2026-01-01T00:00:00Z');
            DELETE FROM goals WHERE id = 6;
            INSERT INTO goal_logs(goal_id, content_md, author, entry_type, created_at)
            VALUES (2, '旧日志', 'agent', 'milestone', '2026-01-02T00:00:00Z');
            """
        )
        await conn.commit()

    db = Database(db_path)
    await db.connect()
    try:
        repo = Repository(db)
        active = await repo.get_goal(1)
        archived = await repo.get_goal(2)
        assert active is not None and active["status"] == "active"
        assert archived is not None and archived["status"] == "archived"
        assert archived["parent_id"] == 1
        log = await repo.get_goal_log(2, 1)
        assert log is not None and log["content_md"] == "旧日志"
        assert await db.fetchall("PRAGMA foreign_key_check") == []
        seq_row = await db.fetchone(
            "SELECT seq FROM sqlite_sequence WHERE name = 'goals'"
        )
        assert seq_row is not None and int(seq_row["seq"]) >= 6
        ddl = await db.fetchone(
            "SELECT sql FROM sqlite_master WHERE type = 'table' AND name = 'goals'"
        )
        assert "archived" in ddl["sql"]
        assert "'completed'" not in ddl["sql"].lower()

        async with db.transaction() as conn:
            cur = await conn.execute(
                "INSERT INTO goals(title, status, created_at, updated_at) "
                "VALUES ('新归档目标', 'archived', '2026-01-03T00:00:00Z', '2026-01-03T00:00:00Z')"
            )
            new_id = int(cur.lastrowid)
            assert new_id > 6
            await conn.execute(
                "INSERT INTO goal_logs(goal_id, content_md, author, entry_type, created_at) "
                "VALUES (?, '新日志', 'user', 'note', '2026-01-03T00:00:00Z')",
                (new_id,),
            )
        with pytest.raises(aiosqlite.IntegrityError):
            async with db.transaction() as conn:
                await conn.execute(
                    "INSERT INTO goals(title, status, created_at, updated_at) "
                    "VALUES ('非法状态', 'completed', '2026-01-03T00:00:00Z', '2026-01-03T00:00:00Z')"
                )
        assert await db.fetchall("PRAGMA foreign_key_check") == []
    finally:
        await db.close()

    # Reconnecting stays idempotent and preserves migrated data.
    reopened = Database(db_path)
    await reopened.connect()
    try:
        repo = Repository(reopened)
        assert (await repo.get_goal(2))["status"] == "archived"
        assert (await repo.get_goal(new_id))["status"] == "archived"
    finally:
        await reopened.close()


@pytest.mark.asyncio
async def test_goal_list_recent_logs_archived_count_and_event_payloads(app, client, auth_headers):
    active = await client.post(
        "/api/v1/goals", headers=auth_headers, json={"title": "保持运动"}
    )
    assert active.status_code == 201
    active_id = active.json()["id"]
    archived = await client.post(
        "/api/v1/goals",
        headers=auth_headers,
        json={"title": "完成旧项目", "status": "completed"},
    )
    assert archived.status_code == 201
    assert archived.json()["status"] == "archived"
    archived_id = archived.json()["id"]

    log_ids = []
    for index in range(3):
        log = await client.post(
            f"/api/v1/goals/{active_id}/logs",
            headers=auth_headers,
            json={"content_md": f"日志 {index}", "entry_type": "note"},
        )
        assert log.status_code == 201
        log_ids.append(log.json()["id"])

    listing = await client.get("/api/v1/goals?status=active", headers=auth_headers)
    assert listing.status_code == 200
    body = listing.json()
    assert body["active_count"] == 1
    assert body["archived_count"] == 1
    assert body["count"] == 1
    item = body["items"][0]
    assert [entry["id"] for entry in item["recent_logs"]] == [log_ids[2], log_ids[1]]
    assert item["latest_log"]["id"] == log_ids[2]

    archived_listing = (
        await client.get("/api/v1/goals?status=archived", headers=auth_headers)
    ).json()
    assert [g["id"] for g in archived_listing["items"]] == [archived_id]
    assert archived_listing["archived_count"] == 1

    legacy_listing = (
        await client.get("/api/v1/goals?status=completed", headers=auth_headers)
    ).json()
    assert [g["id"] for g in legacy_listing["items"]] == [archived_id]

    patched = await client.patch(
        f"/api/v1/goals/{active_id}",
        headers=auth_headers,
        json={"status": "completed"},
    )
    assert patched.status_code == 200
    assert patched.json()["status"] == "archived"
    after = (await client.get("/api/v1/goals?status=all", headers=auth_headers)).json()
    assert after["active_count"] == 0
    assert after["archived_count"] == 2

    events = (await client.get("/api/v1/events?since=0", headers=auth_headers)).json()["events"]
    goal_events = [event for event in events if event["type"].startswith("goal.")]
    assert {
        "goal.created",
        "goal.updated",
        "goal.log_created",
    } <= {event["type"] for event in goal_events}
    assert all("archived_count" in event["payload"] for event in goal_events)
    assert all("active_count" in event["payload"] for event in goal_events)
    updated_event = [event for event in goal_events if event["type"] == "goal.updated"][-1]
    assert updated_event["payload"]["changes"]["status"] == "archived"
    assert updated_event["payload"]["archived_count"] == 2


async def test_goal_log_cursor_follows_timestamp_and_id(app):
    services = app.state.services
    parent = await services.create_goal(title="parent")
    child = await services.create_goal(title="child", parent_id=parent["id"])
    for goal in (parent, child, parent):
        await services.repo.add_goal_log(goal["id"], "note")
    async with services.repo.db.transaction() as conn:
        await conn.execute(
            "UPDATE goal_logs SET created_at = CASE WHEN id=3 THEN '2025-01-01T00:00:00Z' "
            "ELSE '2026-01-01T00:00:00Z' END"
        )
    summary = (await services.list_goals())["items"][0]
    assert [row["id"] for row in summary["recent_logs"]] == [2, 1]
    assert summary["recent_logs"][0]["subgoal_title"] == "child"
    first = await services.get_goal_detail(parent["id"], limit=2)
    assert [row["id"] for row in first["logs"]] == [2, 1]
    assert first["has_more"]
    second = await services.get_goal_detail(parent["id"], limit=2, before_id=1)
    assert [row["id"] for row in second["logs"]] == [3]
    assert not second["has_more"]


@pytest.mark.parametrize("legacy", [False, True])
async def test_goal_log_page_after_cursor_row_deleted(app, client, auth_headers, legacy):
    services = app.state.services
    goal = await services.create_goal(title="Paging")
    goal_id = goal["id"]
    for i in range(4):
        await services.repo.add_goal_log(goal_id, str(i))
    if not legacy:
        async with services.repo.db.transaction() as conn:
            await conn.execute(
                "UPDATE goal_logs SET created_at = CASE WHEN id=4 THEN '2025-01-01T00:00:00Z' "
                "ELSE '2026-01-01T00:00:00Z' END"
            )
    url = f"/api/v1/goals/{goal_id}"
    first = (await client.get(url, params={"limit": 2}, headers=auth_headers)).json()
    cursor = first["logs"][-1]
    assert first["has_more"]
    await services.delete_goal_log(goal_id, cursor["id"])
    params = {"limit": 2, "before_id": cursor["id"]}
    if not legacy:
        params["before_created_at"] = cursor["created_at"]
    second = (await client.get(url, params=params, headers=auth_headers)).json()
    assert [row["id"] for row in second["logs"]] == ([2, 1] if legacy else [1, 4])
    assert not second["has_more"]
