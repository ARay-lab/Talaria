from __future__ import annotations

import asyncio
import json
import sqlite3
from datetime import datetime, timedelta, timezone
from pathlib import Path
from zoneinfo import ZoneInfo

import httpx
import pytest
from mcp.server.mcpserver.exceptions import ToolError

from talaria_server.config import Settings
from talaria_server.db import Database, Repository
from talaria_server.hermes import HermesClient
from talaria_server.mcp.tools import send_message_tool
from talaria_server.wakeup import (
    DEFAULT_CONFIG,
    build_wakeup_prompt,
    in_quiet_hours,
)

SHANGHAI = ZoneInfo("Asia/Shanghai")


def _iso(value: datetime) -> str:
    return value.astimezone(timezone.utc).isoformat(timespec="milliseconds")


class FakeWakeupHermes:
    def __init__(
        self,
        services=None,
        *,
        mode: str = "silent",
        text: str = "来自自主查看的消息",
        error: str = "boom",
        delay: float = 0.0,
    ) -> None:
        self.services = services
        self.mode = mode
        self.text = text
        self.error = error
        self.delay = delay
        self.calls: list[dict] = []
        self.active = 0
        self.max_active = 0

    async def wakeup_turn(self, prompt: str, *, conversation: str, session_key: str, instructions=None) -> str:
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
            if self.delay:
                await asyncio.sleep(self.delay)
            if self.mode == "error":
                raise RuntimeError(self.error)
            if self.mode == "send":
                assert f"wakeup_id={conversation}" in prompt
                await send_message_tool(self.services, text=self.text, wakeup_id=conversation)
            return '{"action":"silent"}'
        finally:
            self.active -= 1

    async def close(self) -> None:
        pass


async def _configure(services, **overrides):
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


def _setup(services, now: datetime, rng_value: float = 0.0, **hermes_kwargs):
    services.wakeup.clock = lambda: now
    services.wakeup.rng = lambda: rng_value
    fake = FakeWakeupHermes(services, **hermes_kwargs)
    services.wakeup.hermes = fake
    return fake


async def _message_count(services) -> int:
    row = await services.repo.db.fetchone("SELECT COUNT(*) AS n FROM messages")
    return int(row["n"])


async def test_wakeup_defaults_get_requires_auth_and_returns_default_config(
    client, auth_headers
):
    unauth = await client.get("/api/v1/settings/wakeup")
    assert unauth.status_code == 401

    response = await client.get("/api/v1/settings/wakeup", headers=auth_headers)
    assert response.status_code == 200
    data = response.json()
    assert data["configured"] is True
    assert data["config"] == DEFAULT_CONFIG
    assert data["recent_logs"] == []
    assert data["state"]["daily_wakeups"] == 0
    assert "am_wakeups" not in data["state"]
    assert "pm_wakeups" not in data["state"]
    assert "current_half" not in data["state"]
    assert data["state"]["daily_sent"] == 0
    assert data["state"]["day_key"]
    assert data["state"]["timezone"] == "Asia/Shanghai"


async def test_legacy_wakeup_config_migrates_to_daily_limit_and_removes_old_key(app):
    services = app.state.services
    legacy = {
        **DEFAULT_CONFIG,
        "max_wakeups_per_half_day": 7,
    }
    legacy.pop("max_wakeups_per_day", None)
    await services.repo.set_app_setting("wakeup", legacy)

    config = await services.wakeup.load_config()
    assert config["max_wakeups_per_day"] == 14
    assert "max_wakeups_per_half_day" not in config
    stored = await services.repo.get_app_setting("wakeup")
    assert stored["max_wakeups_per_day"] == 14
    assert "max_wakeups_per_half_day" not in stored

    # Values above the new range are capped at 20.
    stored["max_wakeups_per_day"] = None
    stored.pop("max_wakeups_per_day")
    stored["max_wakeups_per_half_day"] = 15
    await services.repo.set_app_setting("wakeup", stored)
    assert (await services.wakeup.load_config())["max_wakeups_per_day"] == 20

    # PATCH with the legacy key remains accepted for old clients.
    patched = await services.wakeup.update_config({"max_wakeups_per_half_day": 3})
    assert patched["max_wakeups_per_day"] == 6
    assert "max_wakeups_per_half_day" not in patched


def test_quiet_hours_cross_midnight_same_day_and_equal_bounds():
    def local(hour: int, minute: int) -> datetime:
        return datetime(2026, 12, 29, hour, minute, tzinfo=SHANGHAI)

    # Cross-midnight 23:00-08:30
    assert not in_quiet_hours(local(22, 59), "23:00", "08:30")
    assert in_quiet_hours(local(23, 0), "23:00", "08:30")
    assert in_quiet_hours(local(1, 15), "23:00", "08:30")
    assert in_quiet_hours(local(8, 29), "23:00", "08:30")
    assert not in_quiet_hours(local(8, 30), "23:00", "08:30")
    # Same-day 13:00-15:00
    assert not in_quiet_hours(local(12, 59), "13:00", "15:00")
    assert in_quiet_hours(local(13, 0), "13:00", "15:00")
    assert in_quiet_hours(local(14, 59), "13:00", "15:00")
    assert not in_quiet_hours(local(15, 0), "13:00", "15:00")
    # Equal bounds disable the quiet window.
    assert not in_quiet_hours(local(12, 0), "12:00", "12:00")


async def test_skipped_disabled_and_quiet_hours_logged(app):
    services = app.state.services
    # 2026-12-29 15:00 UTC = 23:00 Asia/Shanghai (cross-midnight quiet start)
    now = datetime(2026, 12, 29, 15, 0, tzinfo=timezone.utc)
    fake = _setup(services, now, rng_value=0.0)
    await _configure(services, enabled=False)

    disabled = await services.wakeup.check_and_wake()
    assert disabled["outcome"] == "skipped_disabled"
    assert disabled["triggered"] is False
    assert fake.calls == []

    await _configure(services, enabled=True, quiet_start="23:00", quiet_end="08:30")
    quiet = await services.wakeup.check_and_wake()
    assert quiet["outcome"] == "skipped_quiet_hours"
    assert "23:00" in quiet["reason"] and "08:30" in quiet["reason"]
    assert quiet["triggered"] is False
    assert fake.calls == []

    logs = await services.repo.list_wakeup_logs()
    assert [log["outcome"] for log in logs] == [
        "skipped_quiet_hours",
        "skipped_disabled",
    ]


async def test_active_turn_and_recent_chat_grace_skip(app, settings):
    services = app.state.services
    now = datetime(2026, 12, 29, 4, 0, tzinfo=timezone.utc)  # 12:00 Shanghai
    fake = _setup(services, now, rng_value=0.9, mode="silent")
    await _configure(services, recent_chat_grace_minutes=30)

    # Active generation turn blocks regardless of messages.
    services.chat._active[999] = object()
    try:
        active = await services.wakeup.check_and_wake()
    finally:
        services.chat._active.pop(999, None)
    assert active["outcome"] == "skipped_active_chat"
    assert fake.calls == []

    segment = await services.repo.get_or_create_active_segment()
    recent = await services.repo.add_message(
        segment["id"], "user", "SECRET-RECENT-CHAT", source_type="user"
    )
    async with services.repo.db.transaction() as conn:
        await conn.execute(
            "UPDATE messages SET created_at=? WHERE id=?",
            (_iso(now - timedelta(minutes=10)), recent["id"]),
        )
    blocked = await services.wakeup.check_and_wake()
    assert blocked["outcome"] == "skipped_active_chat"
    assert "30" in blocked["reason"]
    assert fake.calls == []

    # 31 minutes old is outside the grace period; probability now decides.
    async with services.repo.db.transaction() as conn:
        await conn.execute(
            "UPDATE messages SET created_at=? WHERE id=?",
            (_iso(now - timedelta(minutes=31)), recent["id"]),
        )
    allowed = await services.wakeup.check_and_wake()
    assert allowed["outcome"] == "skipped_probability"
    assert fake.calls == []


async def test_daily_wakeup_limit_and_natural_day_reset_without_am_pm_split(app, settings):
    services = app.state.services
    now = datetime(2026, 12, 29, 4, 0, tzinfo=timezone.utc)  # 2026-12-29 12:00 Shanghai
    fake = _setup(services, now, rng_value=0.0, mode="silent")
    await _configure(
        services,
        max_wakeups_per_day=1,
        max_messages_per_day=10,
        cooldown_hours=0.5,
    )

    first = await services.wakeup.check_and_wake()
    assert first["outcome"] == "woken_silent"
    state = await services.repo.get_wakeup_state()
    assert state["day_key"] == "2026-12-29"
    assert state["daily_wakeups"] == 1
    assert state["daily_sent"] == 0

    # Cooldown elapsed, but the natural-day wakeup slot is already full
    # even in the other half of the day.
    services.wakeup.clock = lambda: now + timedelta(hours=3)
    limited = await services.wakeup.check_and_wake()
    assert limited["outcome"] == "skipped_daily_wakeup_limit"
    assert "1" in limited["reason"]
    assert "half" not in limited["details"]

    # Cross local midnight -> counters reset while timestamps stay for cooldown.
    next_day = now + timedelta(hours=12, minutes=30)  # 2026-12-30 00:30 Shanghai
    services.wakeup.clock = lambda: next_day
    after_midnight = await services.wakeup.check_and_wake()
    assert after_midnight["outcome"] == "woken_silent"
    state = await services.repo.get_wakeup_state()
    assert state["day_key"] == "2026-12-30"
    assert state["daily_wakeups"] == 1
    assert state["daily_sent"] == 0
    # Last wake timestamp remains to prevent a midnight cooldown bypass.
    assert state["last_wakeup_at"] is not None
    assert len(fake.calls) == 2

    # Same natural day afternoon still counts against the same daily limit.
    pm_time = next_day + timedelta(hours=12)  # 2026-12-30 12:30 Shanghai
    services.wakeup.clock = lambda: pm_time
    pm_limited = await services.wakeup.check_and_wake()
    assert pm_limited["outcome"] == "skipped_daily_wakeup_limit"


async def test_daily_limit_counts_sent_messages_only(app, settings):
    services = app.state.services
    now = datetime(2026, 12, 29, 4, 0, tzinfo=timezone.utc)
    fake = _setup(services, now, rng_value=0.0, mode="silent")
    await _configure(
        services, max_messages_per_day=1, max_wakeups_per_day=5, cooldown_hours=0.5
    )

    silent = await services.wakeup.check_and_wake()
    assert silent["outcome"] == "woken_silent"
    state = await services.repo.get_wakeup_state()
    assert state["daily_sent"] == 0

    services.wakeup.clock = lambda: now + timedelta(minutes=40)
    fake.mode = "send"
    fake.text = "今天第一条主动消息"
    sent = await services.wakeup.check_and_wake()
    assert sent["outcome"] == "woken_sent"
    state = await services.repo.get_wakeup_state()
    assert state["daily_sent"] == 1
    assert state["last_sent_at"] is not None
    assert sent["sent_message_id"] is not None

    services.wakeup.clock = lambda: now + timedelta(hours=2)
    limited = await services.wakeup.check_and_wake()
    assert limited["outcome"] == "skipped_daily_limit"
    assert len(fake.calls) == 2


async def test_probability_cooldown_and_force_bypasses_gates(app, settings):
    services = app.state.services
    now = datetime(2026, 12, 29, 4, 0, tzinfo=timezone.utc)  # 12:00 Shanghai
    fake = _setup(services, now, rng_value=0.9, mode="silent")
    await _configure(
        services,
        probability=0.2,
        cooldown_hours=3.0,
        max_wakeups_per_day=2,
        max_messages_per_day=4,
    )

    missed = await services.wakeup.check_and_wake()
    assert missed["outcome"] == "skipped_probability"
    assert "20%" in missed["reason"]
    assert fake.calls == []

    services.wakeup.rng = lambda: 0.0
    woke = await services.wakeup.check_and_wake()
    assert woke["outcome"] == "woken_silent"
    state = await services.repo.get_wakeup_state()
    assert state["last_wakeup_at"] == _iso(now)

    # 1 hour later: still inside 3h cooldown.
    services.wakeup.clock = lambda: now + timedelta(hours=1)
    cooled = await services.wakeup.check_and_wake()
    assert cooled["outcome"] == "skipped_cooldown"
    assert "3" in cooled["reason"]

    # Force ignores quiet hours, limits, cooldown and probability.
    quiet_night = datetime(2026, 12, 29, 15, 30, tzinfo=timezone.utc)  # 23:30 Shanghai
    services.wakeup.clock = lambda: quiet_night
    services.wakeup.rng = lambda: 0.99
    await _configure(
        services,
        quiet_start="23:00",
        quiet_end="08:30",
        max_wakeups_per_day=1,
        max_messages_per_day=1,
        cooldown_hours=24.0,
        probability=0.05,
    )
    await services.repo.save_wakeup_state(
        {
            "day_key": "2026-12-29",
            "daily_wakeups": 2,
            "daily_sent": 1,
            "last_wakeup_at": _iso(quiet_night - timedelta(minutes=5)),
            "last_sent_at": _iso(quiet_night - timedelta(minutes=5)),
            "last_check_at": _iso(quiet_night),
            "updated_at": _iso(quiet_night),
        }
    )
    fake.mode = "send"
    fake.text = "强制唤醒验证"
    forced = await services.wakeup.check_and_wake(force=True)
    assert forced["outcome"] == "woken_sent"
    assert len(fake.calls) == 2
    state = await services.repo.get_wakeup_state()
    assert state["daily_sent"] == 2

    # Force still respects disabled and active conversation.
    await _configure(services, enabled=False)
    disabled = await services.wakeup.check_and_wake(force=True)
    assert disabled["outcome"] == "skipped_disabled"

    await _configure(services, enabled=True)
    services.chat._active[1000] = object()
    try:
        active = await services.wakeup.check_and_wake(force=True)
    finally:
        services.chat._active.pop(1000, None)
    assert active["outcome"] == "skipped_active_chat"


async def test_silent_wake_keeps_light_session_isolated_and_no_recent_chat_injected(
    app, settings
):
    services = app.state.services
    now = datetime(2026, 12, 29, 4, 0, tzinfo=timezone.utc)  # 12:00 Shanghai, Tuesday
    fake = _setup(services, now, rng_value=0.0, mode="silent")
    await _configure(services, recent_chat_grace_minutes=0, max_wakeups_per_day=3)

    segment = await services.repo.get_or_create_active_segment()
    recent = await services.repo.add_message(
        segment["id"], "user", "SECRET-RECENT-CHAT-CONTENT", source_type="user"
    )
    async with services.repo.db.transaction() as conn:
        await conn.execute(
            "UPDATE messages SET created_at=? WHERE id=?",
            (_iso(now - timedelta(minutes=1)), recent["id"]),
        )
    count_before = await _message_count(services)

    log = await services.wakeup.check_and_wake()
    assert log["outcome"] == "woken_silent"
    assert log["triggered"] is True
    assert log["sent_message_id"] is None
    assert await _message_count(services) == count_before
    user_messages = await services.repo.db.fetchall(
        "SELECT * FROM messages WHERE role = 'user'"
    )
    assert len(user_messages) == 1

    assert len(fake.calls) == 1
    call = fake.calls[0]
    assert call["prompt"].startswith("[自主查看窗口 · 2026-12-29 12:00 周二]")
    assert "只返回 JSON" in call["prompt"]
    assert "SECRET-RECENT-CHAT-CONTENT" not in call["prompt"]
    assert call["conversation"].startswith("talaria-wakeup-2026-12-29-")
    assert call["session_key"] == f"{settings.hermes_session_key}:wakeup"
    state = await services.repo.get_wakeup_state()
    assert state["daily_wakeups"] == 1
    assert state["daily_sent"] == 0
    assert state["last_wakeup_at"] == _iso(now)
    assert state["last_sent_at"] is None

    # Custom prompt is appended as supplementary guidance.
    await _configure(
        services,
        recent_chat_grace_minutes=0,
        max_wakeups_per_day=3,
        custom_prompt="顺便看看天气。",
    )
    services.wakeup.clock = lambda: now + timedelta(hours=1)
    second = await services.wakeup.check_and_wake()
    assert second["outcome"] == "woken_silent"
    second_prompt = fake.calls[1]["prompt"]
    assert second_prompt.rstrip().endswith("补充指引：\n顺便看看天气。")
    assert "SECRET-RECENT-CHAT-CONTENT" not in second_prompt


async def test_woken_sent_and_woken_error_and_timeout(app, settings):
    services = app.state.services
    now = datetime(2026, 12, 29, 4, 0, tzinfo=timezone.utc)
    fake = _setup(services, now, rng_value=0.0, mode="send", text="新的主动消息")
    await _configure(services, custom_prompt="", max_wakeups_per_day=5)

    baseline = await services.repo.latest_proactive_message_id()
    sent = await services.wakeup.check_and_wake()
    assert sent["outcome"] == "woken_sent"
    assert sent["triggered"] is True
    assert sent["sent_message_id"] is not None
    assert sent["sent_message_id"] > baseline
    message = await services.repo.get_message(sent["sent_message_id"])
    assert message["source_type"] == "proactive"
    assert message["content_md"] == "新的主动消息"
    state = await services.repo.get_wakeup_state()
    assert state["daily_sent"] == 1
    assert state["last_sent_at"] is not None
    assert state["daily_wakeups"] == 1

    # Error from Hermes is logged as woken_error without raising.
    fake.mode = "error"
    fake.error = "hermes exploded"
    services.wakeup.clock = lambda: now + timedelta(hours=1)
    errored = await services.wakeup.check_and_wake()
    assert errored["outcome"] == "woken_error"
    assert errored["triggered"] is True
    assert "hermes exploded" in errored["reason"]
    assert errored["details"]["error"] == "hermes exploded"
    state = await services.repo.get_wakeup_state()
    assert state["daily_sent"] == 1  # no message sent
    assert state["daily_wakeups"] == 2

    # Timeout is also caught as woken_error.
    fake.mode = "silent"
    fake.delay = 0.2
    settings.hermes_timeout_seconds = 0.02
    services.wakeup.clock = lambda: now + timedelta(hours=2)
    timed_out = await services.wakeup.check_and_wake()
    assert timed_out["outcome"] == "woken_error"
    assert "超时" in timed_out["reason"]

    logs = await services.repo.list_wakeup_logs()
    assert [entry["outcome"] for entry in logs] == [
        "woken_error",
        "woken_error",
        "woken_sent",
    ]


async def test_hermes_wakeup_turn_payload_and_headers(settings):
    captured = {}

    def handler(request: httpx.Request) -> httpx.Response:
        captured["host"] = request.url.host
        captured["path"] = request.url.path
        captured["headers"] = {k.lower(): v for k, v in request.headers.items()}
        captured["json"] = json.loads(request.content)
        body = (
            'data: {"type":"response.completed","response":{"id":"r_wake",'
            '"status":"completed","output":[{"type":"message","content":'
            '[{"type":"output_text","text":"done"}]}]}}\n\n'
        )
        return httpx.Response(
            200, headers={"content-type": "text/event-stream"}, content=body.encode()
        )

    client = HermesClient(settings, transport=httpx.MockTransport(handler))
    result = await client.wakeup_turn(
        "prompt text",
        conversation="talaria-wakeup-2026-12-29-abc",
        session_key="talaria-test:wakeup",
    )
    assert result == "done"
    assert captured["host"] == "hermes.test"
    assert captured["headers"]["authorization"] == "Bearer hermes-key"
    assert captured["path"] == "/v1/responses"
    assert captured["json"]["input"] == "prompt text"
    assert captured["json"]["store"] is False
    assert captured["json"]["stream"] is True
    assert captured["json"]["conversation"] == "talaria-wakeup-2026-12-29-abc"
    assert captured["headers"]["x-hermes-session-key"] == "talaria-test:wakeup"
    await client.close()


async def test_api_patch_validation_and_trigger_endpoints(
    app, settings, client, auth_headers
):
    services = app.state.services
    now = datetime(2026, 12, 29, 4, 0, tzinfo=timezone.utc)
    fake = _setup(services, now, rng_value=0.0, mode="silent")
    await _configure(services)

    for method, path in [
        ("get", "/api/v1/settings/wakeup"),
        ("patch", "/api/v1/settings/wakeup"),
        ("post", "/api/v1/settings/wakeup/trigger"),
    ]:
        request = getattr(client, method)
        response = await request(path, json={}) if method != "get" else await request(path)
        assert response.status_code == 401

    patched = await client.patch(
        "/api/v1/settings/wakeup",
        headers=auth_headers,
        json={
            "enabled": False,
            "quiet_start": "22:30",
            "quiet_end": "07:15",
            "max_wakeups_per_day": 5,
            "max_messages_per_day": 9,
            "cooldown_hours": 1.5,
            "probability": 0.5,
            "recent_chat_grace_minutes": 15,
            "custom_prompt": "补充一点",
        },
    )
    assert patched.status_code == 200, patched.text
    config = patched.json()["config"]
    assert config["enabled"] is False
    assert config["quiet_start"] == "22:30"
    assert config["quiet_end"] == "07:15"
    assert config["max_wakeups_per_day"] == 5
    assert "max_wakeups_per_half_day" not in config
    assert config["max_messages_per_day"] == 9
    assert config["cooldown_hours"] == 1.5
    assert config["probability"] == 0.5
    assert config["recent_chat_grace_minutes"] == 15
    assert config["custom_prompt"] == "补充一点"
    assert config["timezone"] == "Asia/Shanghai"

    # Partial update keeps other fields.
    partial = await client.patch(
        "/api/v1/settings/wakeup",
        headers=auth_headers,
        json={"enabled": True},
    )
    assert partial.status_code == 200
    assert partial.json()["config"]["quiet_start"] == "22:30"

    # Legacy PATCH key converts to the new natural-day field without error.
    legacy = await client.patch(
        "/api/v1/settings/wakeup",
        headers=auth_headers,
        json={"max_wakeups_per_half_day": 3},
    )
    assert legacy.status_code == 200, legacy.text
    legacy_config = legacy.json()["config"]
    assert legacy_config["max_wakeups_per_day"] == 6
    assert "max_wakeups_per_half_day" not in legacy_config

    invalid_payloads = [
        {"quiet_start": "8:30"},
        {"quiet_end": "24:00"},
        {"timezone": "Mars/Olympus"},
        {"timezone": ""},
        {"max_wakeups_per_day": 0},
        {"max_wakeups_per_day": 21},
        {"max_wakeups_per_half_day": 0},
        {"max_wakeups_per_half_day": 11},
        {"max_messages_per_day": 21},
        {"cooldown_hours": 0.1},
        {"cooldown_hours": 25},
        {"probability": 0.01},
        {"probability": 1.5},
        {"recent_chat_grace_minutes": 241},
        {"enabled": None},
        {"unknown_field": 1},
        {"custom_prompt": "x" * 4001},
    ]
    for payload in invalid_payloads:
        response = await client.patch(
            "/api/v1/settings/wakeup", headers=auth_headers, json=payload
        )
        assert response.status_code == 422, (payload, response.text)

    # Prepare a permissive deterministic config for trigger tests.
    await client.patch(
        "/api/v1/settings/wakeup",
        headers=auth_headers,
        json={
            "enabled": True,
            "timezone": "Asia/Shanghai",
            "quiet_start": "00:00",
            "quiet_end": "00:00",
            "max_wakeups_per_day": 3,
            "max_messages_per_day": 4,
            "cooldown_hours": 0.5,
            "probability": 0.2,
            "recent_chat_grace_minutes": 0,
            "custom_prompt": "",
        },
    )

    dry = await client.post(
        "/api/v1/settings/wakeup/trigger",
        headers=auth_headers,
        json={"dry_run": True},
    )
    assert dry.status_code == 200, dry.text
    dry_data = dry.json()
    assert dry_data["log"]["outcome"] == "dry_run_ready"
    assert dry_data["log"]["triggered"] is False
    assert dry_data["state"]["daily_wakeups"] == 0
    assert fake.calls == []
    assert dry_data["recent_logs"][0]["outcome"] == "dry_run_ready"

    # Trigger without body is accepted; probability miss skips Hermes.
    services.wakeup.rng = lambda: 0.9
    noop = await client.post("/api/v1/settings/wakeup/trigger", headers=auth_headers)
    assert noop.status_code == 200
    assert noop.json()["log"]["outcome"] == "skipped_probability"
    assert fake.calls == []

    fake.mode = "send"
    fake.text = "通过 API 强制唤醒"
    forced = await client.post(
        "/api/v1/settings/wakeup/trigger",
        headers=auth_headers,
        json={"force": True},
    )
    assert forced.status_code == 200, forced.text
    forced_data = forced.json()
    assert forced_data["log"]["outcome"] == "woken_sent"
    assert forced_data["log"]["sent_message_id"] is not None
    assert forced_data["state"]["daily_sent"] == 1

    history = await client.get("/api/v1/messages", headers=auth_headers)
    messages = history.json()["messages"]
    assert any(m["content_md"] == "通过 API 强制唤醒" for m in messages)
    assert all(m["role"] != "user" for m in messages)


async def test_wakeup_logs_trim_to_50_and_sqlite_migration_is_idempotent(
    tmp_path: Path,
):
    db_path = tmp_path / "legacy.db"
    first = Database(db_path)
    await first.connect()
    from talaria_server.db import Repository

    repo = Repository(first)
    segment = await repo.get_or_create_active_segment()
    await repo.add_message(segment["id"], "user", "旧数据保留", source_type="user")
    await first.close()

    # Simulate an existing database created before issue #66.
    conn = sqlite3.connect(db_path)
    conn.execute("DROP TABLE wakeup_logs")
    conn.execute("DROP TABLE wakeup_requests")
    conn.execute("DROP TABLE wakeup_state")
    conn.execute("DROP TABLE app_settings")
    conn.commit()
    assert {
        row[0]
        for row in conn.execute(
            "SELECT name FROM sqlite_master WHERE type='table' AND name LIKE '%wakeup%'"
        )
    } == set()
    conn.close()

    migrated = Database(db_path)
    await migrated.connect()
    repo = Repository(migrated)
    tables = {
        row["name"]
        for row in await migrated.fetchall(
            "SELECT name FROM sqlite_master WHERE type = 'table'"
        )
    }
    assert {"app_settings", "wakeup_state", "wakeup_logs", "wakeup_requests"} <= tables
    log_cols = {
        row["name"] for row in await migrated.fetchall("PRAGMA table_info(wakeup_logs)")
    }
    assert log_cols == {
        "id",
        "checked_at",
        "triggered",
        "outcome",
        "reason",
        "sent_message_id",
        "details_json",
    }
    state_cols = {
        row["name"] for row in await migrated.fetchall("PRAGMA table_info(wakeup_state)")
    }
    assert state_cols == {
        "id",
        "day_key",
        "daily_wakeups",
        "daily_sent",
        "last_wakeup_at",
        "last_sent_at",
        "last_check_at",
        "updated_at",
    }
    assert await repo.get_app_setting("x") is None
    await repo.set_app_setting("x", {"hello": "世界"})
    await repo.set_app_setting("x", {"hello": "再次"})
    assert await repo.get_app_setting("x") == {"hello": "再次"}
    await repo.save_wakeup_state(
        {
            "day_key": "2026-12-29",
            "daily_wakeups": 3,
            "daily_sent": 3,
            "last_wakeup_at": "2026-12-29T04:00:00.000+00:00",
            "last_sent_at": "2026-12-29T04:01:00.000+00:00",
            "last_check_at": "2026-12-29T04:02:00.000+00:00",
            "updated_at": "2026-12-29T04:02:00.000+00:00",
        }
    )
    await repo.save_wakeup_state(
        {
            "day_key": "2026-12-29",
            "daily_wakeups": 9,
            "daily_sent": 6,
            "last_wakeup_at": None,
            "last_sent_at": None,
            "last_check_at": None,
            "updated_at": "2026-12-29T05:00:00.000+00:00",
        }
    )
    state = await repo.get_wakeup_state()
    assert state is not None and state["daily_wakeups"] == 9 and state["daily_sent"] == 6
    for index in range(60):
        await repo.add_wakeup_log(
            checked_at=f"2026-12-29T04:{index:02d}:00.000+00:00",
            triggered=index % 2 == 0,
            outcome="skipped_probability",
            reason=str(index),
            details={"index": index},
        )
    logs = await repo.list_wakeup_logs(100)
    assert len(logs) == 50
    assert logs[0]["reason"] == "59"
    assert logs[-1]["reason"] == "10"
    assert logs[0]["details"] == {"index": 59}
    old = await repo.add_message(segment["id"], "assistant", "旧回复", source_type="agent")
    assert old["content_md"] == "旧回复"
    await migrated.close()

    # Second boot over the migrated database stays clean and keeps data.
    again = Database(db_path)
    await again.connect()
    repo = Repository(again)
    assert await repo.get_app_setting("x") == {"hello": "再次"}
    assert len(await repo.list_wakeup_logs()) == 50
    assert any(
        row["content_md"] == "旧数据保留"
        for row in await again.fetchall("SELECT content_md FROM messages")
    )
    await again.close()


async def test_legacy_wakeup_state_migration_backfills_daily_wakeups(tmp_path: Path):
    db_path = tmp_path / "legacy-state.db"
    conn = sqlite3.connect(db_path)
    conn.execute(
        """
        CREATE TABLE wakeup_state (
            id INTEGER PRIMARY KEY CHECK(id = 1),
            day_key TEXT NOT NULL,
            am_wakeups INTEGER NOT NULL DEFAULT 0,
            pm_wakeups INTEGER NOT NULL DEFAULT 0,
            daily_sent INTEGER NOT NULL DEFAULT 0,
            last_wakeup_at TEXT,
            last_sent_at TEXT,
            last_check_at TEXT,
            updated_at TEXT NOT NULL
        )
        """
    )
    conn.execute(
        "INSERT INTO wakeup_state(id, day_key, am_wakeups, pm_wakeups, daily_sent, updated_at) "
        "VALUES (1, '2026-12-29', 2, 3, 1, '2026-12-29T04:00:00.000+00:00')"
    )
    conn.commit()
    conn.close()

    db = Database(db_path)
    await db.connect()
    try:
        row = await Repository(db).get_wakeup_state()
        assert row is not None
        assert row["daily_wakeups"] == 5
        columns = {
            r["name"] for r in await db.fetchall("PRAGMA table_info(wakeup_state)")
        }
        assert "daily_wakeups" in columns
    finally:
        await db.close()

    # Re-running migration must not backfill/overwrite current daily_wakeups again.
    conn = sqlite3.connect(db_path)
    conn.execute("UPDATE wakeup_state SET daily_wakeups = 7 WHERE id = 1")
    conn.commit()
    conn.close()
    db = Database(db_path)
    await db.connect()
    try:
        row = await Repository(db).get_wakeup_state()
        assert row is not None and row["daily_wakeups"] == 7
    finally:
        await db.close()


def test_wakeup_scheduler_env_toggle(monkeypatch):
    monkeypatch.delenv("TALARIA_WAKEUP_SCHEDULER_ENABLED", raising=False)
    assert Settings.from_env().wakeup_scheduler_enabled is True
    monkeypatch.setenv("TALARIA_WAKEUP_SCHEDULER_ENABLED", "false")
    assert Settings.from_env().wakeup_scheduler_enabled is False
    monkeypatch.setenv("TALARIA_WAKEUP_SCHEDULER_ENABLED", "1")
    assert Settings.from_env().wakeup_scheduler_enabled is True


async def test_scheduler_task_starts_only_when_enabled(settings):
    from talaria_server.main import create_app

    disabled = create_app(settings)
    async with disabled.router.lifespan_context(disabled):
        assert disabled.state.services.wakeup._scheduler_task is None

    enabled_settings = Settings(
        talaria_token=settings.talaria_token,
        database_path=settings.database_path,
        attachments_dir=settings.attachments_dir,
        hermes_base_url=settings.hermes_base_url,
        hermes_api_key=settings.hermes_api_key,
        hermes_session_key=settings.hermes_session_key,
        wakeup_scheduler_enabled=True,
    )
    enabled = create_app(enabled_settings)
    async with enabled.router.lifespan_context(enabled):
        task = enabled.state.services.wakeup._scheduler_task
        assert task is not None and not task.done()
    assert task.done()


def test_build_wakeup_prompt_custom_guidance():
    local = datetime(2026, 12, 29, 12, 0, tzinfo=SHANGHAI)
    base = build_wakeup_prompt(local)
    assert base.startswith("[自主查看窗口 · 2026-12-29 12:00 周二]")
    assert "补充指引" not in base
    with_custom = build_wakeup_prompt(local, "  今晚提醒早点睡  ")
    assert with_custom == f"{base}\n\n补充指引：\n今晚提醒早点睡"


@pytest.mark.parametrize(("limit", "force", "expected"), [(1, False, 1), (2, False, 1), (2, True, 1)])
async def test_concurrent_wakeup_sends_charge_each_message(app, limit, force, expected):
    services = app.state.services
    fake = _setup(services, datetime(2026, 12, 29, 10, tzinfo=SHANGHAI))
    await _configure(services, max_messages_per_day=limit)
    results = []

    async def turn(prompt, *, conversation, session_key, instructions=None):
        results.extend(await asyncio.gather(*(
            send_message_tool(services, text=str(i), wakeup_id=conversation)
            for i in range(3)
        ), return_exceptions=True))

    fake.wakeup_turn = turn
    log = await services.wakeup.check_and_wake(force=force)
    assert log["outcome"] == "woken_sent"
    assert sum(isinstance(r, ValueError) for r in results) == 3 - expected
    assert sorted(r["id"] for r in results if isinstance(r, dict)) == log["details"]["sent_message_ids"]
    assert await _message_count(services) == expected
    assert (await services.repo.get_wakeup_state())["daily_sent"] == expected
    assert len(await services.repo.list_events(0)) == expected


async def test_wakeup_error_after_send_keeps_charge_and_message_id(app):
    services = app.state.services
    fake = _setup(services, datetime(2026, 12, 29, 10, tzinfo=SHANGHAI))
    await _configure(services, max_messages_per_day=1)

    async def turn(prompt, *, conversation, session_key, instructions=None):
        await send_message_tool(services, text="sent before failure", wakeup_id=conversation)
        raise RuntimeError("after send")

    fake.wakeup_turn = turn
    log = await services.wakeup.check_and_wake()
    assert log["outcome"] == "woken_error"
    assert (await services.repo.get_message(log["sent_message_id"]))["content_md"] == "sent before failure"
    assert (await services.repo.get_wakeup_state())["daily_sent"] == 1
    assert (await services.wakeup.check_and_wake())["outcome"] == "skipped_daily_limit"


async def test_unrelated_mcp_message_during_silent_wakeup_and_stale_id(app):
    services = app.state.services
    fake = _setup(services, datetime(2026, 12, 29, 10, tzinfo=SHANGHAI))
    await _configure(services)
    entered, done = asyncio.Event(), asyncio.Event()

    async def turn(prompt, *, conversation, session_key, instructions=None):
        entered.set()
        await done.wait()
        return '{"action":"silent"}'

    fake.wakeup_turn = turn
    check = asyncio.create_task(services.wakeup.check_and_wake())
    await asyncio.wait_for(entered.wait(), 3)
    try:
        await send_message_tool(services, text="unrelated")
        with pytest.raises(ValueError, match="wakeup_id"):
            await send_message_tool(services, text="wrong", wakeup_id="wrong-id")
    finally:
        done.set()
    log = await check
    assert log["outcome"] == "woken_silent"
    assert log["sent_message_id"] is None
    with pytest.raises(ValueError, match="wakeup_id"):
        await send_message_tool(services, text="late", wakeup_id=log["details"]["conversation"])
    assert await _message_count(services) == 1
    assert (await services.repo.get_wakeup_state())["daily_sent"] == 0


async def test_wakeup_eof_without_completion_is_error(app, settings):
    services = app.state.services
    _setup(services, datetime(2026, 12, 29, 10, tzinfo=SHANGHAI))
    await _configure(services)

    def handler(request):
        return httpx.Response(
            200, headers={"content-type": "text/event-stream"},
            content=b'data: {"type":"response.created","response":{"id":"r"}}\n\n',
        )

    hermes = HermesClient(settings, transport=httpx.MockTransport(handler))
    services.wakeup.hermes = hermes
    try:
        log = await services.wakeup.check_and_wake()
        assert log["outcome"] == "woken_error"
        assert "未收到完成事件" in log["reason"]
    finally:
        await hermes.close()


async def test_registered_wakeup_tool_and_failed_insert_rollback(app):
    services = app.state.services
    fake = _setup(services, datetime(2026, 12, 29, 10, tzinfo=SHANGHAI))
    await _configure(services, max_messages_per_day=1)

    async def turn(prompt, *, conversation, session_key, instructions=None):
        # The failed insert must return the only slot to this wakeup.
        with pytest.raises(sqlite3.IntegrityError):
            await services.wakeup.add_message(conversation, -1, "invalid segment", None)
        result = await app.state.mcp.call_tool(
            "talaria_send_wakeup_message", {"text": "registered tool", "wakeup_id": conversation}
        )
        assert not result.is_error

    fake.wakeup_turn = turn
    log = await services.wakeup.check_and_wake()
    assert log["outcome"] == "woken_sent", log
    assert await _message_count(services) == 1
    assert (await services.repo.get_wakeup_state())["daily_sent"] == 1


async def test_wakeup_tool_requires_current_id_and_ordinary_reminders_are_independent(app):
    services = app.state.services
    fake = _setup(services, datetime(2026, 12, 29, 10, tzinfo=SHANGHAI))
    await _configure(services)
    mcp = app.state.mcp
    name = "talaria_send_wakeup_message"
    ids = []

    async def turn(prompt, *, conversation, session_key, instructions=None):
        ids.append(conversation)
        assert name in prompt
        for args in ({}, {"wakeup_id": None}, {"wakeup_id": ""}):
            with pytest.raises(ToolError):
                await mcp.call_tool(name, {"text": "missing", **args})
        with pytest.raises(ToolError):
            await mcp.call_tool("talaria_send_message", {"text": "legacy", "wakeup_id": conversation})
        result = await mcp.call_tool("talaria_send_message", {"text": "ordinary"})
        assert not result.is_error
        return '{"action":"silent"}'

    fake.wakeup_turn = turn
    log = await services.wakeup.check_and_wake(force=True)
    assert log["outcome"] == "woken_silent", log
    with pytest.raises(ToolError):
        await mcp.call_tool(name, {"text": "late", "wakeup_id": ids[0]})
    assert await _message_count(services) == 1
    assert (await services.repo.get_wakeup_state())["daily_sent"] == 0


@pytest.mark.parametrize("before_launch", [True, False])
async def test_chat_admitted_after_precheck_takes_priority(app, monkeypatch, before_launch):
    services = app.state.services
    fake = _setup(services, datetime(2026, 12, 29, 10, tzinfo=SHANGHAI))
    await _configure(services)
    entered, resume = asyncio.Event(), asyncio.Event()
    original = services.wakeup._recent_chat

    async def pause_after_check(now, grace):
        result = await original(now, grace)
        entered.set()
        await resume.wait()
        return result

    async def turn(prompt, *, conversation, session_key, instructions=None):
        entered.set()
        await resume.wait()
        await send_message_tool(services, text="do not send", wakeup_id=conversation)

    async def finish_chat(turn, *args, **kwargs):
        services.chat._active.pop(turn.id, None)

    monkeypatch.setattr(services.chat, "_run", finish_chat)
    if before_launch:
        monkeypatch.setattr(services.wakeup, "_recent_chat", pause_after_check)
    else:
        fake.wakeup_turn = turn
    check = asyncio.create_task(services.wakeup.check_and_wake())
    try:
        await asyncio.wait_for(entered.wait(), 2)
        await asyncio.wait_for(services.chat.submit("hello"), 2)
    finally:
        resume.set()
    log = await check
    state = await services.repo.get_wakeup_state()
    if before_launch:
        assert log["outcome"] == "skipped_active_chat"
        assert not fake.calls and state["daily_wakeups"] == 0
    else:
        assert "聊天活动" in log["reason"]
    assert state["daily_sent"] == 0
    assert await _message_count(services) == 1
    assert all(e.type != "chat.proactive" for e in await services.repo.list_events(0))


async def test_concurrent_disjoint_patches_preserve_both(client, auth_headers):
    url = "/api/v1/settings/wakeup"
    results = await asyncio.gather(
        client.patch(url, headers=auth_headers, json={"enabled": False, "quiet_start": "21:45"}),
        client.patch(url, headers=auth_headers, json={"max_messages_per_day": 7}),
    )
    assert all(r.status_code == 200 for r in results)
    config = (await client.get(url, headers=auth_headers)).json()["config"]
    assert config["enabled"] is False
    assert config["quiet_start"] == "21:45"
    assert config["max_messages_per_day"] == 7


async def test_busy_manual_wakeup_rejected_and_lost_response_replayed(app, client, auth_headers):
    services = app.state.services
    fake = _setup(services, datetime(2026, 12, 29, 10, tzinfo=SHANGHAI))
    await _configure(services)
    url = "/api/v1/settings/wakeup/trigger"
    body = {"force": True, "client_request_id": "retry-me"}
    entered, resume = asyncio.Event(), asyncio.Event()
    original = fake.wakeup_turn

    async def turn(*args, **kwargs):
        entered.set()
        await resume.wait()
        return await original(*args, **kwargs)

    fake.wakeup_turn = turn
    background = asyncio.create_task(services.wakeup.check_and_wake())
    try:
        await asyncio.wait_for(entered.wait(), 2)
        busy = await asyncio.wait_for(client.post(url, headers=auth_headers, json=body), 1)
        assert busy.status_code == 409
    finally:
        resume.set()
        await background
    fake.mode = "send"
    first = await client.post(url, headers=auth_headers, json=body)
    retry = await client.post(url, headers=auth_headers, json=body)
    assert first.status_code == retry.status_code == 200
    assert first.json()["log"] == retry.json()["log"]
    assert len(fake.calls) == 2 and await _message_count(services) == 1
    assert retry.json()["state"]["daily_sent"] == 1


async def test_main_mcp_exposes_wakeup_tool_and_removes_wakeup_endpoint(app, client, settings):
    async def rpc(path, token, method="tools/list", params=None):
        return await client.post(
            path,
            headers={
                "Authorization": f"Bearer {token}",
                "Accept": "application/json, text/event-stream",
                "Host": "127.0.0.1:8765",
            },
            json={"jsonrpc": "2.0", "id": 1, "method": method, "params": params or {}},
        )

    assert (await rpc("/mcp", "wrong-token")).status_code == 401
    assert (await rpc("/mcp/wakeup", settings.talaria_token)).status_code == 404

    listed = await rpc("/mcp", settings.talaria_token)
    assert listed.status_code == 200, listed.text
    tool_names = {t["name"] for t in listed.json()["result"]["tools"]}
    assert {
        "talaria_send_message",
        "talaria_send_wakeup_message",
        "talaria_publish_feed",
        "talaria_list_feed_feedback",
    } <= tool_names

    # Outside an active wakeup window, talaria_send_wakeup_message rejects invalid wakeup_id.
    rejected = await rpc(
        "/mcp",
        settings.talaria_token,
        "tools/call",
        {
            "name": "talaria_send_wakeup_message",
            "arguments": {"text": "invalid", "wakeup_id": "not-active"},
        },
    )
    assert rejected.status_code == 200
    body = rejected.json()
    assert "error" in body or body["result"]["isError"]


async def test_wakeup_works_out_of_the_box_via_main_hermes_and_main_mcp(tmp_path: Path, monkeypatch):
    from httpx import ASGITransport
    from talaria_server.main import create_app

    for var in (
        "TALARIA_WAKEUP_HERMES_URL",
        "TALARIA_WAKEUP_HERMES_KEY",
        "TALARIA_WAKEUP_MCP_TOKEN",
        "TALARIA_WAKEUP_SCHEDULER_ENABLED",
    ):
        monkeypatch.delenv(var, raising=False)
    monkeypatch.setenv("TALARIA_TOKEN", "main-token")
    monkeypatch.setenv("TALARIA_DB_PATH", str(tmp_path / "talaria.db"))
    monkeypatch.setenv("TALARIA_ATTACHMENTS_DIR", str(tmp_path / "attachments"))
    monkeypatch.setenv("HERMES_BASE_URL", "http://hermes.main.test")
    monkeypatch.setenv("HERMES_API_KEY", "main-hermes-key")
    monkeypatch.setenv("HERMES_SESSION_KEY", "talaria-main")

    env_settings = Settings.from_env()
    assert env_settings.wakeup_scheduler_enabled is True
    app = create_app(env_settings)

    captured_requests: list[dict] = []
    send_via_mcp = False
    http_client: httpx.AsyncClient | None = None

    async def handler(request: httpx.Request) -> httpx.Response:
        body_json = json.loads(request.content)
        captured_requests.append(
            {
                "host": request.url.host,
                "path": request.url.path,
                "auth": request.headers.get("authorization"),
                "session_key": request.headers.get("x-hermes-session-key"),
                "store": body_json.get("store"),
                "conversation": body_json.get("conversation"),
            }
        )
        if send_via_mcp:
            assert http_client is not None
            conversation = body_json["conversation"]
            mcp_resp = await http_client.post(
                "/mcp",
                headers={
                    "Authorization": "Bearer main-token",
                    "Accept": "application/json, text/event-stream",
                    "Host": "127.0.0.1:8765",
                },
                json={
                    "jsonrpc": "2.0",
                    "id": 1,
                    "method": "tools/call",
                    "params": {
                        "name": "talaria_send_wakeup_message",
                        "arguments": {
                            "text": f"hello from {conversation}",
                            "wakeup_id": conversation,
                        },
                    },
                },
            )
            assert mcp_resp.status_code == 200
            assert not mcp_resp.json()["result"].get("isError")
        sse = (
            'data: {"type":"response.completed","response":{"id":"r_main",'
            '"status":"completed","output":[{"type":"message","content":'
            '[{"type":"output_text","text":"ok"}]}]}}\n\n'
        )
        return httpx.Response(
            200, headers={"content-type": "text/event-stream"}, content=sse.encode()
        )

    async with app.router.lifespan_context(app):
        services = app.state.services
        assert services.wakeup._scheduler_task is not None
        assert not services.wakeup._scheduler_task.done()

        # Replace main HermesClient with one using MockTransport on the same Settings.
        await services.hermes.close()
        services.hermes = HermesClient(env_settings, transport=httpx.MockTransport(handler))
        now = datetime(2026, 12, 29, 10, tzinfo=SHANGHAI)
        services.wakeup.clock = lambda: now
        services.wakeup.rng = lambda: 0.0
        await _configure(services, max_messages_per_day=3, max_wakeups_per_day=3)

        headers = {"Authorization": "Bearer main-token"}
        async with httpx.AsyncClient(
            transport=ASGITransport(app=app), base_url="http://test"
        ) as c:
            http_client = c
            payload = (await c.get("/api/v1/settings/wakeup", headers=headers)).json()
            assert payload["configured"] is True

            # 1. Preflight (dry run)
            dry = (
                await c.post(
                    "/api/v1/settings/wakeup/trigger",
                    headers=headers,
                    json={"dry_run": True},
                )
            ).json()
            assert dry["log"]["outcome"] == "dry_run_ready"
            assert not captured_requests

            # 2. Automatic wakeup via main Hermes + main /mcp
            send_via_mcp = True
            auto_log = await services.wakeup.check_and_wake(source="scheduler")
            assert auto_log["outcome"] == "woken_sent"
            assert auto_log["sent_message_id"] is not None

            # 3. Forced wakeup via API + main Hermes + main /mcp
            forced = (
                await c.post(
                    "/api/v1/settings/wakeup/trigger",
                    headers=headers,
                    json={"force": True},
                )
            ).json()
            assert forced["log"]["outcome"] == "woken_sent"
            assert forced["log"]["sent_message_id"] is not None
            assert forced["state"]["daily_sent"] == 2

    assert len(captured_requests) == 2
    for req in captured_requests:
        assert req["host"] == "hermes.main.test"
        assert req["path"] == "/v1/responses"
        assert req["auth"] == "Bearer main-hermes-key"
        assert req["session_key"] == "talaria-main:wakeup"
        assert req["store"] is False
        assert req["conversation"].startswith("talaria-wakeup-2026-12-29-")


async def test_manual_send_then_cancel_and_retry_after_restart(settings):
    from talaria_server.main import create_app

    now = datetime(2026, 12, 29, 10, tzinfo=SHANGHAI)
    args = dict(source="manual", force=True, client_request_id="lost-response")
    first = create_app(settings)
    async with first.router.lifespan_context(first):
        services = first.state.services
        fake = _setup(services, now)
        await _configure(services, max_messages_per_day=1)
        sent = asyncio.Event()

        async def turn(prompt, *, conversation, session_key, instructions=None):
            await send_message_tool(services, text="only once", wakeup_id=conversation)
            sent.set()
            await asyncio.Event().wait()

        fake.wakeup_turn = turn
        task = asyncio.create_task(services.wakeup.check_and_wake(**args))
        await asyncio.wait_for(sent.wait(), 2)
        task.cancel()
        with pytest.raises(asyncio.CancelledError):
            await task
        assert not await services.repo.list_wakeup_logs()

    second = create_app(settings)
    async with second.router.lifespan_context(second):
        services = second.state.services
        fake = _setup(services, now, mode="send")
        replay = await services.wakeup.check_and_wake(**args)
        assert replay["outcome"] == "woken_sent"
        assert replay["sent_message_id"] == await services.repo.latest_proactive_message_id()
        assert not fake.calls
        assert await _message_count(services) == 1
        state = await services.repo.get_wakeup_state()
        assert state["daily_sent"] == state["daily_wakeups"] == 1


async def test_disable_after_precheck_prevents_reservation(app, monkeypatch):
    services = app.state.services
    fake = _setup(services, datetime(2026, 12, 29, 10, tzinfo=SHANGHAI))
    await _configure(services)
    entered, resume = asyncio.Event(), asyncio.Event()

    async def wait_for_settings(now, grace):
        entered.set()
        await resume.wait()
        return False

    monkeypatch.setattr(services.wakeup, "_recent_chat", wait_for_settings)
    task = asyncio.create_task(services.wakeup.check_and_wake(force=True))
    try:
        await asyncio.wait_for(entered.wait(), 2)
        await services.wakeup.update_config({"enabled": False})
    finally:
        resume.set()
    assert (await task)["outcome"] == "skipped_disabled"
    assert not fake.calls
    state = await services.repo.get_wakeup_state()
    assert state["last_wakeup_at"] is None and state["daily_wakeups"] == 0


@pytest.mark.parametrize("mcp", [True, False])
async def test_json_wakeup_single_delivery(app, mcp):
    services = app.state.services
    fake = _setup(services, datetime(2026, 12, 29, 10, tzinfo=SHANGHAI))
    await _configure(services)

    async def turn(prompt, *, conversation, session_key, instructions):
        assert "JSON" in instructions and conversation not in instructions
        if mcp:
            await send_message_tool(services, text="MCP", wakeup_id=conversation)
        return '```json\n{"action":"send","text":"JSON","openui_dsl":null}\n```'

    fake.wakeup_turn = turn
    log = await services.wakeup.check_and_wake()
    assert log["outcome"] == "woken_sent"
    message = await services.repo.get_message(log["sent_message_id"])
    assert message["content_md"] == ("MCP" if mcp else "JSON")
    assert await _message_count(services) == 1
    assert (await services.repo.get_wakeup_state())["daily_sent"] == 1
    event, = await services.repo.list_events(0)
    assert event.type == "chat.proactive" and event.notify["level"] == "normal"


@pytest.mark.parametrize(("raw", "reason"), [
    ("ok", "JSON"), ('{"action":"skip"}', "action"),
    ('{"action":"send","text":" "}', "text"),
    ('{"action":"send","text":"x","notify_level":[]}', "notify_level"),
    ('{"action":"send","text":"x","openui_dsl":1}', "openui_dsl"),
])
async def test_invalid_wakeup_reply(app, raw, reason):
    services = app.state.services
    fake = _setup(services, datetime(2026, 12, 29, 10, tzinfo=SHANGHAI))
    await _configure(services)

    async def turn(*args, **kwargs):
        return raw

    fake.wakeup_turn = turn
    log = await services.wakeup.check_and_wake()
    assert log["outcome"] == "woken_error" and reason in log["reason"]
    assert await _message_count(services) == 0


@pytest.mark.parametrize("reason", ["静默时段", "聊天活动", "上限"])
async def test_json_rechecks_guards_after_model_call(app, reason):
    services = app.state.services
    now = datetime(2026, 12, 29, 10, tzinfo=SHANGHAI)
    fake = _setup(services, now)
    await _configure(services, quiet_start="11:00", quiet_end="12:00", max_messages_per_day=1)

    async def turn(*args, **kwargs):
        if reason == "静默时段":
            services.wakeup.clock = lambda: now + timedelta(hours=1)
        elif reason == "聊天活动":
            services.chat.admission_count += 1
        else:
            state = dict(await services.repo.get_wakeup_state())
            state["daily_sent"] = 1
            await services.repo.save_wakeup_state(state)
        return '{"action":"send","text":"blocked"}'

    fake.wakeup_turn = turn
    log = await services.wakeup.check_and_wake()
    assert log["outcome"] == "woken_error" and reason in log["reason"]
    assert await _message_count(services) == 0


async def test_mcp_wins_during_json_media_processing(app, monkeypatch):
    services = app.state.services
    fake = _setup(services, datetime(2026, 12, 29, 10, tzinfo=SHANGHAI))
    await _configure(services)
    extract = services.extract_inline_media

    async def turn(prompt, *, conversation, **kwargs):
        async def race(text):
            if text == "JSON":
                await send_message_tool(services, text="MCP", wakeup_id=conversation)
            return await extract(text)

        monkeypatch.setattr(services, "extract_inline_media", race)
        return '{"action":"send","text":"JSON"}'

    fake.wakeup_turn = turn
    log = await services.wakeup.check_and_wake()
    assert log["outcome"] == "woken_sent"
    assert await _message_count(services) == 1
    assert (await services.repo.get_message(log["sent_message_id"]))["content_md"] == "MCP"
    assert len(await services.repo.list_events(0)) == 1
