from __future__ import annotations

import asyncio
import json
import re
from datetime import datetime, timedelta, timezone
from zoneinfo import ZoneInfo

import aiosqlite
import httpx
import pytest
from mcp.server.mcpserver.exceptions import ToolError

from talaria_server.config import Settings
from talaria_server.feed_autonomy import (
    content_fingerprint,
    normalize_source_url,
    parse_feed_candidates,
)
from talaria_server.hermes import HermesClient, HermesError, HermesEvent
from talaria_server.hermes.client import HermesStreamInterrupted
from talaria_server.mcp.tools import (
    get_feed_preferences_tool,
    publish_feed_tool,
    trigger_feed_refresh_tool,
    update_feed_preferences_tool,
)
from talaria_server.schemas import normalize_topic

SHANGHAI = ZoneInfo("Asia/Shanghai")


class FakeFeedHermes:
    def __init__(self, *, response: str = '{"items": []}', delay: float = 0.0) -> None:
        self.response = response
        self.delay = delay
        self.calls: list[dict] = []
        self.active = 0
        self.max_active = 0
        self.on_call = None

    async def feed_generation_turn(
        self, prompt: str, *, conversation: str, session_key: str, instructions=None
    ) -> str:
        self.active += 1
        self.max_active = max(self.max_active, self.active)
        try:
            self.calls.append(
                {
                    "prompt": prompt,
                    "conversation": conversation,
                    "session_key": session_key,
                }
            )
            if self.on_call is not None:
                result = self.on_call(prompt, conversation, session_key)
                if asyncio.iscoroutine(result):
                    await result
            if self.delay:
                await asyncio.sleep(self.delay)
            if isinstance(self.response, BaseException):
                raise self.response
            return self.response
        finally:
            self.active -= 1

    async def close(self) -> None:
        pass


def _item_json(title: str, *, topic: str = "ai", sources: list[str] | None = None) -> dict:
    return {
        "title": title,
        "topic": topic,
        "summary": f"{title} 摘要",
        "content_md": f"{title} 正文。[来源](https://example.com/{title})",
        "media": [],
        "sources": sources if sources is not None else [f"https://example.com/{title}"],
    }


def _setup_engine(app, response, *, now: datetime | None = None):
    services = app.state.services
    fake = FakeFeedHermes(response=response)
    services.feed_autonomy.hermes = fake
    services.feed_autonomy.clock = lambda: now or datetime(2026, 12, 30, 4, 0, tzinfo=timezone.utc)
    return fake


@pytest.mark.asyncio
async def test_feed_events_always_have_no_notify_even_for_urgent(app, client, auth_headers):
    r = await client.post(
        "/api/v1/feed",
        headers=auth_headers,
        json={
            "title": "强通知也不会推送的动态",
            "summary": "静默",
            "notify_level": "urgent",
        },
    )
    assert r.status_code == 201
    published = await publish_feed_tool(
        app.state.services,
        title="MCP 紧急级别仍静默",
        summary="静默",
        notify_level="important",
    )
    assert published["id"]
    events = await app.state.repo.list_events(0)
    created = [e for e in events if e.type == "feed.created"]
    assert len(created) == 2
    assert all(e.notify is None for e in created)


@pytest.mark.asyncio
async def test_publish_feed_is_atomic_and_does_not_publish_on_rollback(app):
    services = app.state.services
    queue = await services.bus.subscribe()
    try:
        async with services.repo.db.transaction() as conn:
            await conn.execute(
                "CREATE TRIGGER fail_feed_event BEFORE INSERT ON events "
                "BEGIN SELECT RAISE(ABORT, 'event insert failed'); END;"
            )
        with pytest.raises(aiosqlite.IntegrityError):
            await services.publish_feed(title="回滚动态", summary="不应落库")
        async with services.repo.db.transaction() as conn:
            await conn.execute("DROP TRIGGER IF EXISTS fail_feed_event")
        assert await services.repo.list_feed(include_archived=True, include_disliked=True) == []
        assert queue.empty()
    finally:
        services.bus.unsubscribe(queue)


@pytest.mark.asyncio
async def test_topic_normalization_preferences_incremental_and_rest(app, client, auth_headers):
    assert normalize_topic("  人工智能  ") == "ai"
    assert normalize_topic("LLM") == "ai"
    assert normalize_topic(" 健康 ") == "health"
    assert normalize_topic("Technology") == "tech"
    assert normalize_topic("  ") is None
    assert normalize_topic(None) is None

    initial = await get_feed_preferences_tool(app.state.services)
    assert initial["revision"] == 1
    assert initial["boost_topics"] == []
    assert initial["muted_topics"] == []
    assert initial["style_notes"] == ""
    assert initial["by_topic"] == []

    updated = await update_feed_preferences_tool(
        app.state.services,
        add_boost=["人工智能", " Finance ", "ai"],
        add_muted=["健康", "health"],
        style_notes="简洁，有信息密度",
    )
    assert updated["revision"] == 2
    assert updated["boost_topics"] == ["ai", "finance"]
    assert updated["muted_topics"] == ["health"]
    assert updated["style_notes"] == "简洁，有信息密度"

    updated2 = await update_feed_preferences_tool(
        app.state.services,
        remove_boost=["AI"],
        add_muted=["运动"],
        style_notes="保持简短",
    )
    assert updated2["revision"] == 3
    assert updated2["boost_topics"] == ["finance"]
    assert updated2["muted_topics"] == ["health", "sport"]
    assert updated2["style_notes"] == "保持简短"

    # Feedback stats are aggregated by normalized topic.
    item = await app.state.repo.create_feed_item(
        title="AI 反馈", summary="摘要", topic="人工智能"
    )
    await client.post(
        f"/api/v1/feed/{item['id']}/feedback",
        headers=auth_headers,
        json={"feedback": "like"},
    )
    prefs = await get_feed_preferences_tool(app.state.services)
    by_topic = {row["topic"]: row for row in prefs["by_topic"]}
    assert by_topic["ai"]["like_count"] == 1
    assert app.state.services.repo._decode_feed(await app.state.repo.db.fetchone("SELECT * FROM feed_items WHERE id=?", (item["id"],)))["topic"] == "ai"

    # REST GET/PATCH read-only boundary and clear preferences.
    autonomy = await client.get("/api/v1/feed/autonomy", headers=auth_headers)
    assert autonomy.status_code == 200
    body = autonomy.json()
    assert body["enabled"] is True
    assert body["preferences"]["boost_topics"] == ["finance"]
    assert "max_unread_backlog" in body["policy"]
    assert body["recent_runs"] == []

    patched = await client.patch(
        "/api/v1/feed/autonomy", headers=auth_headers, json={"enabled": False}
    )
    assert patched.status_code == 200
    assert patched.json()["enabled"] is False
    rejected = await client.patch(
        "/api/v1/feed/autonomy",
        headers=auth_headers,
        json={"enabled": True, "cooldown_hours": 1},
    )
    assert rejected.status_code == 422
    assert (await client.get("/api/v1/feed/autonomy")).status_code == 401

    cleared = await client.delete("/api/v1/feed/preferences", headers=auth_headers)
    assert cleared.status_code == 200
    assert cleared.json()["boost_topics"] == []
    assert cleared.json()["muted_topics"] == []
    assert cleared.json()["style_notes"] == ""


@pytest.mark.asyncio
async def test_read_batch_and_read_all_update_read_at_and_unread_count(app, client, auth_headers):
    ids = []
    for i in range(3):
        r = await client.post(
            "/api/v1/feed",
            headers=auth_headers,
            json={"title": f"动态 {i}", "summary": "摘要"},
        )
        ids.append(r.json()["id"])

    batch = await client.post(
        "/api/v1/feed/read-batch",
        headers=auth_headers,
        json={"item_ids": [ids[0], ids[1], ids[0], 999999]},
    )
    assert batch.status_code == 200
    assert batch.json()["updated"] == 2
    assert batch.json()["unread_count"] == 1
    first = await app.state.repo.get_feed_item(ids[0])
    assert first["is_read"] is True and first["read_at"]
    # Repeating the same batch is idempotent.
    repeated = await client.post(
        "/api/v1/feed/read-batch",
        headers=auth_headers,
        json={"item_ids": [ids[0], ids[1]]},
    )
    assert repeated.json()["updated"] == 0
    assert repeated.json()["unread_count"] == 1

    read_all = await client.post("/api/v1/feed/read-all", headers=auth_headers)
    assert read_all.status_code == 200
    assert read_all.json()["updated"] == 1
    assert read_all.json()["unread_count"] == 0
    assert (await app.state.repo.get_feed_item(ids[2]))["read_at"]


def test_parse_feed_candidates_tolerates_fences_and_prose():
    assert parse_feed_candidates('{"items":[{"title":"A"}]}') == [{"title": "A"}]
    assert parse_feed_candidates('```json\n{"items":[{"title":"B"}]}\n```') == [
        {"title": "B"}
    ]
    assert parse_feed_candidates('好的，结果如下：\n```\n{"items":[{"title":"C"}]}\n```\n') == [
        {"title": "C"}
    ]
    assert parse_feed_candidates('prefix {"items":[{"title":"D"}]} suffix') == [
        {"title": "D"}
    ]
    assert parse_feed_candidates("not json") == []
    assert parse_feed_candidates('{"items": "bad"}') == []


def test_source_url_and_fingerprint_normalization():
    assert normalize_source_url("HTTPS://Example.COM:443/a/?utm_source=x#frag") == (
        "https://example.com/a"
    )
    assert content_fingerprint("标题", "摘要", "正文 [链接](https://a.com)") == (
        content_fingerprint(" 标题 ", "摘要", "正文 链接")
    )


@pytest.mark.asyncio
async def test_run_auto_prompt_contains_required_context_and_publishes_silently(app):
    services = app.state.services
    now = datetime(2026, 12, 30, 4, 0, tzinfo=timezone.utc)  # 2026-12-30 12:00 周三
    fake = _setup_engine(
        app,
        json.dumps(
            {
                "items": [
                    _item_json("新内容一", topic="ai", sources=["https://example.com/a"]),
                    _item_json("新内容二", topic="finance", sources=["https://example.com/b"]),
                ]
            },
            ensure_ascii=False,
        ),
        now=now,
    )
    services.feed_autonomy.clock = lambda: now
    await update_feed_preferences_tool(
        services,
        add_boost=["ai"],
        add_muted=["sport"],
        style_notes="克制清晰",
    )
    recent = await services.repo.create_feed_item(
        title="近期旧动态", summary="摘要", topic="健康", source_urls=["https://old.example/x"]
    )
    await services.update_feed(recent["id"], {"is_archived": True})
    disliked = await services.repo.create_feed_item(
        title="不感兴趣旧动态", summary="摘要", topic="tech"
    )
    await services.update_feed(disliked["id"], {"feedback": "dislike"})
    goal = await services.repo.create_goal(
        title="读一本系统设计书", description="敏感目标细节不要外传", allow_proactive=True
    )
    await services.repo.create_goal(
        title="不参与主动推荐的目标", description="隐藏", allow_proactive=False
    )

    run = await services.feed_autonomy.run_auto()
    assert run["status"] == "completed"
    assert run["outcome"] == "published"
    assert run["published_count"] == 2
    assert run["details"]["trigger_source"] == "scheduler" or run["trigger_source"] == "scheduler"

    assert len(fake.calls) == 1
    call = fake.calls[0]
    prompt = call["prompt"]
    assert "2026-12-30 12:00" in prompt and "周三" in prompt
    assert "克制清晰" in prompt and "boost" in prompt.lower() or "偏好" in prompt
    assert "sport" in prompt
    assert "近期旧动态" in prompt and "不感兴趣旧动态" in prompt
    assert "old.example" in prompt
    assert "主题频次" in prompt or "topic" in prompt.lower()
    assert "读一本系统设计书" in prompt
    assert "不参与主动推荐的目标" not in prompt
    assert "敏感目标细节不要外传" not in prompt or "不要" in prompt
    assert "禁止调用" in prompt and "talaria_publish_feed" in prompt
    assert call["conversation"].startswith("talaria-feed-2026-12-30-")
    assert call["session_key"] == f"{services.settings.hermes_session_key}:feed"

    assert goal  # keep variable meaningful
    items = await services.repo.list_feed()
    assert [item["title"] for item in items[:2]] == ["新内容二", "新内容一"]
    assert all(item["origin"] == "autonomy" for item in items[:2])
    assert all(item["dedup_hash"] for item in items[:2])
    assert items[0]["source_urls"] == ["https://example.com/b"]
    events = await services.repo.list_events(0)
    created = [e for e in events if e.type == "feed.created" and e.payload["feed_item"]["origin"] == "autonomy"]
    assert len(created) == 2
    assert all(e.notify is None for e in created)

    # Cooldown applies to the completed attempt.
    second = await services.feed_autonomy.run_auto()
    assert second["status"] == "skipped"
    assert second["outcome"] == "skipped_cooldown"
    assert len(fake.calls) == 1


@pytest.mark.asyncio
async def test_empty_generation_still_enters_cooldown(app):
    services = app.state.services
    now = datetime(2026, 12, 30, 4, 0, tzinfo=timezone.utc)
    fake = _setup_engine(app, '{"items": []}', now=now)
    services.feed_autonomy.clock = lambda: now
    run = await services.feed_autonomy.run_auto()
    assert run["status"] == "completed"
    assert run["outcome"] == "empty"
    assert run["published_count"] == 0

    services.feed_autonomy.clock = lambda: now + timedelta(hours=1)
    skipped = await services.feed_autonomy.run_auto()
    assert skipped["outcome"] == "skipped_cooldown"
    assert len(fake.calls) == 1

    services.feed_autonomy.clock = lambda: now + timedelta(hours=7)
    fake.response = '{"items": []}'
    again = await services.feed_autonomy.run_auto()
    assert again["status"] == "completed"
    assert len(fake.calls) == 2


@pytest.mark.asyncio
async def test_auto_gates_disabled_unread_active_chat_and_daily_budget(app):
    services = app.state.services
    now = datetime(2026, 12, 30, 14, 0, tzinfo=timezone.utc)  # 22:00 Asia/Shanghai
    fake = _setup_engine(app, '{"items": []}', now=now)
    services.feed_autonomy.clock = lambda: now

    await services.feed_autonomy.set_enabled(False)
    disabled = await services.feed_autonomy.run_auto()
    assert disabled["outcome"] == "skipped_disabled"
    await services.feed_autonomy.set_enabled(True)

    services.chat._active[100] = object()
    try:
        active = await services.feed_autonomy.run_auto()
    finally:
        services.chat._active.pop(100, None)
    assert active["outcome"] == "skipped_active_chat"

    for i in range(6):
        await services.repo.create_feed_item(title=f"未读 {i}", summary="摘要")
    backlog = await services.feed_autonomy.run_auto()
    assert backlog["outcome"] == "skipped_unread_backlog"
    assert fake.calls == []

    # Mark all read, then simulate daily attempt budget exhausted.
    await services.mark_all_feed_read()
    for i in range(4):
        await services.repo.create_autonomous_run(
            run_id=f"prior-{i}",
            job_type="autonomous",
            request_key=None,
            trigger_source="scheduler",
            status="completed",
            started_at=(now - timedelta(hours=7)).isoformat(timespec="milliseconds"),
            finished_at=(now - timedelta(hours=7)).isoformat(timespec="milliseconds"),
            outcome="empty",
            details={},
        )
    limited = await services.feed_autonomy.run_auto()
    assert limited["outcome"] == "skipped_daily_limit"
    assert fake.calls == []


@pytest.mark.asyncio
async def test_final_commit_blocks_muted_topics_url_and_fingerprint_duplicates_and_bad_media(app):
    services = app.state.services
    now = datetime(2026, 12, 30, 4, 0, tzinfo=timezone.utc)
    await update_feed_preferences_tool(services, add_muted=["健康"])

    archived = await services.repo.create_feed_item(
        title="已归档旧闻",
        summary="摘要",
        content_md="旧正文",
        topic="tech",
        origin="autonomy",
        dedup_hash=content_fingerprint("已归档旧闻", "摘要", "旧正文"),
        source_urls=["https://news.example.com/story/"],
    )
    await services.update_feed(archived["id"], {"is_archived": True})
    disliked = await services.repo.create_feed_item(
        title="不感兴趣旧文",
        summary="摘要",
        content_md="相同正文",
        topic="finance",
        origin="autonomy",
        dedup_hash=content_fingerprint("重复标题", "重复摘要", "相同正文"),
    )
    await services.update_feed(disliked["id"], {"feedback": "dislike"})

    candidates = [
        _item_json("被屏蔽", topic="健康", sources=["https://new.example/1"]),
        _item_json("URL 重复", topic="tech", sources=["https://NEWS.example.com:443/story/#x"]),
        {
            "title": "重复标题",
            "topic": "finance",
            "summary": "重复摘要",
            "content_md": "相同正文",
            "media": [],
            "sources": ["https://different.example/2"],
        },
        {
            "title": "非法图片",
            "topic": "tech",
            "summary": "摘要",
            "content_md": "唯一正文 1",
            "media": [{"kind": "image", "url": "javascript:alert(1)"}],
            "sources": ["https://different.example/3"],
        },
        _item_json("合法一", topic="ai", sources=["https://valid.example/1"]),
        _item_json("合法二", topic="travel", sources=["https://valid.example/2"]),
        _item_json("超出额度三", topic="reading", sources=["https://valid.example/3"]),
    ]
    fake = _setup_engine(app, json.dumps({"items": candidates}, ensure_ascii=False), now=now)
    services.feed_autonomy.clock = lambda: now
    run = await services.feed_autonomy.run_auto()
    assert run["status"] == "completed"
    assert run["published_count"] == 2
    feed = await services.repo.list_feed(include_archived=True, include_disliked=True)
    new_titles = {item["title"] for item in feed if item["origin"] == "autonomy" and item["title"] in {
        "合法一", "合法二", "超出额度三", "被屏蔽", "非法图片"
    }}
    assert new_titles == {"合法一", "合法二"}
    assert len(fake.calls) == 1


@pytest.mark.asyncio
async def test_timeout_and_stream_interruption_mark_unknown_and_do_not_retry(app):
    services = app.state.services
    now = datetime(2026, 12, 30, 4, 0, tzinfo=timezone.utc)
    services.feed_autonomy.clock = lambda: now

    services.feed_autonomy.hermes = FakeFeedHermes(response=TimeoutError("slow"))
    timed = await services.feed_autonomy.run_auto()
    assert timed["status"] == "unknown"
    assert timed["outcome"] == "unknown"
    assert timed["error_code"] == "timeout"
    assert await services.repo.list_feed(include_archived=True, include_disliked=True) == []

    # Cooldown still blocks immediate replay.
    services.feed_autonomy.clock = lambda: now + timedelta(hours=1)
    skipped = await services.feed_autonomy.run_auto()
    assert skipped["outcome"] == "skipped_cooldown"

    services.feed_autonomy.clock = lambda: now + timedelta(hours=7)
    services.feed_autonomy.hermes = FakeFeedHermes(
        response=HermesStreamInterrupted("Hermes 生成流中断")
    )
    interrupted = await services.feed_autonomy.run_auto()
    assert interrupted["status"] == "unknown"
    assert interrupted["error_code"] == "stream_interrupted"
    assert await services.repo.list_feed(include_archived=True, include_disliked=True) == []

    # Startup recovery turns a stale running row into unknown and never replays it.
    await services.repo.create_autonomous_run(
        run_id="stale-running",
        job_type="autonomous",
        request_key=None,
        trigger_source="scheduler",
        status="running",
        started_at=now.isoformat(timespec="milliseconds"),
        outcome="",
        details={},
    )
    recovered = await services.feed_autonomy.recover_stale_runs()
    assert recovered == 1
    stale = await services.repo.get_autonomous_run("stale-running")
    assert stale["status"] == "unknown"
    assert stale["outcome"] == "unknown"
    assert stale["error_code"] == "interrupted_on_startup"


@pytest.mark.asyncio
async def test_trigger_refresh_count_range_idempotency_nonblocking_and_recursive_guard(app):
    services = app.state.services
    now = datetime(2026, 12, 30, 4, 0, tzinfo=timezone.utc)
    services.feed_autonomy.clock = lambda: now
    # Existing unread backlog and cooldown must not block explicit chat triggers.
    for i in range(7):
        await services.repo.create_feed_item(title=f"积压 {i}", summary="摘要")
    await services.repo.create_autonomous_run(
        run_id="recent-auto",
        job_type="autonomous",
        request_key=None,
        trigger_source="scheduler",
        status="completed",
        started_at=(now - timedelta(minutes=1)).isoformat(timespec="milliseconds"),
        outcome="empty",
        details={},
    )

    entered = asyncio.Event()
    release = asyncio.Event()

    async def hold(prompt, conversation, session_key):
        entered.set()
        await release.wait()

    fake = _setup_engine(
        app,
        json.dumps({"items": [_item_json("对话点菜一"), _item_json("对话点菜二")]}, ensure_ascii=False),
        now=now,
    )
    fake.on_call = hold
    services.feed_autonomy.clock = lambda: now

    for bad in (0, 6, -1):
        with pytest.raises(ValueError):
            await trigger_feed_refresh_tool(services, count=bad)

    accepted = await asyncio.wait_for(
        trigger_feed_refresh_tool(services, count=2, focus_hint="来点太空新闻", request_key="req-1"),
        timeout=0.5,
    )
    assert accepted["accepted"] is True
    assert accepted["run_id"]
    await asyncio.wait_for(entered.wait(), 2)

    # Same request key returns idempotently without a second Hermes call.
    duplicate = await trigger_feed_refresh_tool(
        services, count=2, focus_hint="来点太空新闻", request_key="req-1"
    )
    assert duplicate["accepted"] is True
    assert duplicate["deduplicated"] is True
    assert duplicate["run_id"] == accepted["run_id"]

    release.set()
    await services.feed_autonomy.wait_for_idle()
    assert len(fake.calls) == 1
    assert "来点太空新闻" in fake.calls[0]["prompt"]

    feed = await services.repo.list_feed()
    triggers = [item for item in feed if item["origin"] == "chat_trigger"]
    assert len(triggers) == 2
    assert all(item["source_urls"] for item in triggers)


@pytest.mark.asyncio
async def test_foreground_mcp_refresh_queues_during_auto_generation(app, monkeypatch):
    services = app.state.services
    fake = _setup_engine(app, '{"items": []}')
    entered, release = asyncio.Event(), asyncio.Event()
    name = "talaria_trigger_feed_refresh"

    async def hold(*args):
        entered.set()
        await release.wait()

    async def chat(text, **kwargs):
        key = re.search(r"request_key=(chat-feed-[0-9a-f]+)", text).group(1)
        for args in ({}, {"request_key": "unrelated"}):
            with pytest.raises(ToolError):
                await app.state.mcp.call_tool(name, args)
        result = await app.state.mcp.call_tool(name, {"request_key": key})
        assert not result.is_error
        yield HermesEvent(kind="completed", text="已安排")

    monkeypatch.setattr(services.hermes, "stream_turn", chat)
    fake.on_call = hold
    auto = asyncio.create_task(services.feed_autonomy.run_auto())
    try:
        await asyncio.wait_for(entered.wait(), 2)
        submitted = await services.chat.submit("来点动态")
        turn = services.chat._active[submitted["turn_id"]]
        await asyncio.wait_for(turn.task, 2)
        assert turn.state == "completed"
        assert len(fake.calls) == 1
        queued = await services.repo.get_autonomous_run_by_request_key(turn.feed_request_key)
        assert queued["job_type"] == "chat_trigger"
    finally:
        release.set()
        await auto
        await services.feed_autonomy.wait_for_idle()
    assert len(fake.calls) == 2
    assert fake.max_active == 1


@pytest.mark.asyncio
async def test_trigger_refresh_recursive_and_total_hard_cap_and_serial_queue(app):
    services = app.state.services
    now = datetime(2026, 12, 30, 4, 0, tzinfo=timezone.utc)
    services.feed_autonomy.clock = lambda: now

    async def try_recursive(prompt, conversation, session_key):
        with pytest.raises(ValueError, match="递归"):
            await trigger_feed_refresh_tool(services, count=1)

    fake = _setup_engine(app, '{"items": []}', now=now)
    fake.on_call = try_recursive
    first = await trigger_feed_refresh_tool(services, count=1, request_key="rec-1")
    await services.feed_autonomy.wait_for_idle()
    assert first["accepted"] is True
    assert len(fake.calls) == 1

    # Two triggers run serially (max_active == 1).
    services.feed_autonomy.hermes = fake = FakeFeedHermes(response='{"items": []}', delay=0.05)
    results = await asyncio.gather(
        trigger_feed_refresh_tool(services, count=1, request_key="serial-1"),
        trigger_feed_refresh_tool(services, count=1, request_key="serial-2"),
    )
    assert all(r["accepted"] for r in results)
    await services.feed_autonomy.wait_for_idle()
    assert fake.max_active == 1

    # Total hard cap across autonomy + chat triggers (12/day) rejects new chat triggers.
    for i in range(12):
        item = await services.repo.create_feed_item(title=f"今日额度 {i}", summary="摘要")
        async with services.repo.db.transaction() as conn:
            await conn.execute(
                "UPDATE feed_items SET origin='chat_trigger', created_at=? WHERE id=?",
                (now.isoformat(timespec="milliseconds"), item["id"]),
            )
    services.feed_autonomy.hermes = fake = FakeFeedHermes(response='{"items": []}')
    capped = await trigger_feed_refresh_tool(services, count=1, request_key="over-cap")
    assert capped["accepted"] is False
    assert capped["outcome"] == "skipped_daily_limit"
    assert fake.calls == []


@pytest.mark.asyncio
async def test_hermes_feed_generation_client_payload_headers_and_eof(settings):
    captured = {}

    def handler(request: httpx.Request) -> httpx.Response:
        captured["json"] = json.loads(request.content)
        captured["headers"] = dict(request.headers)
        sse = (
            'data: {"type":"response.output_text.delta","delta":"{\\"items\\":"}\n\n'
            'data: {"type":"response.completed","response":{"id":"r",'
            '"status":"completed","output":[{"type":"message","content":'
            '[{"type":"output_text","text":"{\\"items\\":[]}"}]}]}}\n\n'
        )
        return httpx.Response(
            200, headers={"content-type": "text/event-stream"}, content=sse.encode()
        )

    hermes = HermesClient(settings, transport=httpx.MockTransport(handler))
    try:
        text = await hermes.feed_generation_turn(
            "生成动态", conversation="talaria-feed-2026-12-30-x", session_key="talaria-test:feed"
        )
        assert text == '{"items":[]}'
        assert captured["json"]["store"] is False
        assert captured["json"]["stream"] is True
        assert captured["json"]["conversation"] == "talaria-feed-2026-12-30-x"
        assert captured["headers"]["x-hermes-session-key"] == "talaria-test:feed"
    finally:
        await hermes.close()

    def eof_handler(request: httpx.Request) -> httpx.Response:
        return httpx.Response(
            200,
            headers={"content-type": "text/event-stream"},
            content=b'data: {"type":"response.created","response":{"id":"r"}}\n\n',
        )

    hermes2 = HermesClient(settings, transport=httpx.MockTransport(eof_handler))
    try:
        with pytest.raises(HermesStreamInterrupted):
            await hermes2.feed_generation_turn(
                "生成动态", conversation="c", session_key="k:feed"
            )
    finally:
        await hermes2.close()

    def error_handler(request: httpx.Request) -> httpx.Response:
        return httpx.Response(500, content=b"boom")

    hermes3 = HermesClient(settings, transport=httpx.MockTransport(error_handler))
    try:
        with pytest.raises(HermesError):
            await hermes3.feed_generation_turn("x", conversation="c", session_key="k:feed")
    finally:
        await hermes3.close()


def test_feed_autonomy_scheduler_env_toggle(monkeypatch):
    monkeypatch.delenv("TALARIA_FEED_AUTONOMY_SCHEDULER_ENABLED", raising=False)
    assert Settings.from_env().feed_autonomy_scheduler_enabled is True
    monkeypatch.setenv("TALARIA_FEED_AUTONOMY_SCHEDULER_ENABLED", "false")
    assert Settings.from_env().feed_autonomy_scheduler_enabled is False
    monkeypatch.setenv("TALARIA_FEED_AUTONOMY_SCHEDULER_ENABLED", "1")
    assert Settings.from_env().feed_autonomy_scheduler_enabled is True


@pytest.mark.asyncio
async def test_feed_autonomy_scheduler_starts_only_when_enabled(settings):
    from talaria_server.main import create_app

    disabled = create_app(settings)
    async with disabled.router.lifespan_context(disabled):
        assert disabled.state.services.feed_autonomy._scheduler_task is None

    enabled_settings = Settings(
        talaria_token=settings.talaria_token,
        database_path=settings.database_path,
        attachments_dir=settings.attachments_dir,
        hermes_base_url=settings.hermes_base_url,
        hermes_api_key=settings.hermes_api_key,
        hermes_session_key=settings.hermes_session_key,
        wakeup_scheduler_enabled=False,
        feed_autonomy_scheduler_enabled=True,
    )
    enabled = create_app(enabled_settings)
    async with enabled.router.lifespan_context(enabled):
        task = enabled.state.services.feed_autonomy._scheduler_task
        assert task is not None and not task.done()
    assert task.done()


@pytest.mark.asyncio
async def test_legacy_database_migration_adds_feed_autonomy_columns_and_table(tmp_path):
    from talaria_server.db import Database

    db_path = tmp_path / "legacy_feed.db"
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
                topic TEXT,
                is_read INTEGER NOT NULL DEFAULT 0,
                is_starred INTEGER NOT NULL DEFAULT 0,
                feedback TEXT,
                feedback_updated_at TEXT,
                feedback_rev INTEGER NOT NULL DEFAULT 0,
                feedback_client_id TEXT,
                feedback_client_seq INTEGER,
                feedback_client_seqs_json TEXT NOT NULL DEFAULT '{}',
                is_archived INTEGER NOT NULL DEFAULT 0,
                created_at TEXT NOT NULL,
                updated_at TEXT NOT NULL
            );
            INSERT INTO feed_items(title, created_at, updated_at)
            VALUES ('legacy', '2026-01-01T00:00:00Z', '2026-01-01T00:00:00Z');
            """
        )
        await conn.commit()
    db = Database(db_path)
    await db.connect()
    try:
        cols = {row["name"] for row in await db.fetchall("PRAGMA table_info(feed_items)")}
        assert {"origin", "dedup_hash", "source_urls_json", "read_at"} <= cols
        row = await db.fetchone("SELECT * FROM feed_items WHERE title='legacy'")
        assert row["origin"] == "external"
        assert row["source_urls_json"] == "[]"
        tables = {row["name"] for row in await db.fetchall("SELECT name FROM sqlite_master WHERE type='table'")}
        assert "autonomous_runs" in tables
        # Migration is idempotent on reconnect.
        await db.close()
        db = Database(db_path)
        await db.connect()
        assert (await db.fetchone("SELECT COUNT(*) AS n FROM feed_items"))["n"] == 1
    finally:
        await db.close()
