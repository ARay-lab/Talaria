from __future__ import annotations

import aiosqlite
import pytest

from talaria_server.db import Database
from talaria_server.hermes.client import HermesClient
from talaria_server.hermes.parser import HermesEvent
from talaria_server.interactions import parse_openui_metadata
from talaria_server.openui import (
    TALARIA_CHANNEL_HINT,
    extract_inline_openui,
)


async def _wait_turn(services, turn_id: int) -> None:
    turn = services.chat._active.get(turn_id)
    if turn is not None and turn.task is not None:
        await turn.task


def test_extract_inline_openui_plain_text_untouched():
    text = "普通对话回复\n\n```python\nprint('hello')\n```"
    result = extract_inline_openui(text)
    assert result.content_md == text
    assert result.openui_dsl is None
    assert result.content_blocks is None


def test_extract_inline_openui_interleaved_text_and_card():
    raw = (
        "服务器状态已检查完毕：\n\n"
        "```openui\n"
        'root = Card([Title("HomeLab 状态"), Metric("CPU", "38%", "正常"), Metric("内存", "61%", "8.2 GB")])\n'
        "```\n\n"
        "整体运行平稳，需要查看日志吗？"
    )
    result = extract_inline_openui(raw)
    assert "```openui" not in result.content_md
    assert "root = Card" not in result.content_md
    assert result.content_md == "服务器状态已检查完毕：\n\n整体运行平稳，需要查看日志吗？"
    assert result.openui_dsl is not None
    assert 'Metric("CPU", "38%", "正常")' in result.openui_dsl
    assert result.card_title == "HomeLab 状态"
    assert result.content_blocks == [
        {"type": "markdown", "content": "服务器状态已检查完毕："},
        {
            "type": "openui",
            "dsl": 'root = Card([Title("HomeLab 状态"), Metric("CPU", "38%", "正常"), Metric("内存", "61%", "8.2 GB")])',
        },
        {"type": "markdown", "content": "整体运行平稳，需要查看日志吗？"},
    ]


def test_extract_inline_openui_multiple_blocks_merge_and_preserve_order():
    raw = (
        "第一段说明。\n\n"
        "```openui\n"
        "root = Card([m1])\n"
        'm1 = Metric("CPU", "42%")\n'
        "```\n\n"
        "中间过渡说明：\n\n"
        "```openui\n"
        "root = Card([c1, actions])\n"
        'c1 = ChoiceList("svc", [Choice("jf", "Jellyfin"), Choice("ng", "Nginx")], multi: false)\n'
        'actions = ActionButtons([Action("go", "立即执行", style: "primary")])\n'
        "```\n\n"
        "尾段备注。"
    )
    result = extract_inline_openui(raw)
    assert result.content_md == "第一段说明。\n\n中间过渡说明：\n\n尾段备注。"
    assert result.content_blocks is not None
    assert [b["type"] for b in result.content_blocks] == [
        "markdown",
        "openui",
        "markdown",
        "openui",
        "markdown",
    ]
    assert result.openui_dsl is not None
    meta = parse_openui_metadata(result.openui_dsl)
    assert meta.choices["svc"].options == {"jf": "Jellyfin", "ng": "Nginx"}
    assert meta.actions["go"] == "立即执行"


def test_extract_inline_openui_pure_card_and_bare_call():
    raw = '```openui\nCard([Title("今日概览"), Metric("步数", "8,420")])\n```'
    result = extract_inline_openui(raw)
    assert result.content_md == ""
    assert result.openui_dsl == 'root = Card([Title("今日概览"), Metric("步数", "8,420")])'
    assert result.card_title == "今日概览"
    assert result.content_blocks == [
        {"type": "openui", "dsl": 'root = Card([Title("今日概览"), Metric("步数", "8,420")])'}
    ]


def test_extract_inline_openui_ignores_nested_outer_fence_and_strips_empty():
    nested = (
        "示例格式如下：\n\n"
        "````markdown\n"
        "```openui\n"
        'root = Card([Title("示例")])\n'
        "```\n"
        "````"
    )
    res_nested = extract_inline_openui(nested)
    assert res_nested.openui_dsl is None
    assert res_nested.content_blocks is None
    assert res_nested.content_md == nested

    empty = "正文内容\n\n```openui\n   \n```\n\n继续"
    res_empty = extract_inline_openui(empty)
    assert res_empty.openui_dsl is None
    assert res_empty.content_blocks is None
    assert res_empty.content_md == "正文内容\n\n继续"


@pytest.mark.asyncio
async def test_channel_hint_injected_once_per_segment_and_retries_on_failure(
    app, client, auth_headers
):
    services = app.state.services
    calls: list[dict] = []
    fail_once = {"flag": True}

    class RecordingHermes:
        async def stream_turn(self, text, **kwargs):
            calls.append({"text": text, **kwargs})
            if fail_once["flag"]:
                fail_once["flag"] = False
                raise ConnectionError("temporary failure")
            yield HermesEvent(kind="completed", text="收到", response_id="r-ch")

        async def close(self):
            pass

    services.hermes = RecordingHermes()

    async def submit(text: str):
        resp = await client.post("/api/v1/turns", headers=auth_headers, json={"text": text})
        assert resp.status_code == 202
        await _wait_turn(services, resp.json()["turn_id"])

    # First turn fails -> hint was passed, not marked injected yet.
    await submit("第一条（会失败）")
    assert calls[0]["channel_hint"] == TALARIA_CHANNEL_HINT
    assert "```openui" in calls[0]["channel_hint"]

    # Retry succeeds -> hint injected and now marked for this segment.
    await submit("第一条重试")
    assert calls[1]["channel_hint"] == TALARIA_CHANNEL_HINT

    # Second turn in same segment -> no repeat injection.
    await submit("第二条")
    assert calls[2]["channel_hint"] is None

    # New segment via /new -> fresh injection on its first turn.
    cmd = await client.post("/api/v1/commands/exec", headers=auth_headers, json={"command": "/new"})
    assert cmd.status_code == 200
    await submit("新段落第一条")
    assert calls[3]["channel_hint"] == TALARIA_CHANNEL_HINT
    await submit("新段落第二条")
    assert calls[4]["channel_hint"] is None


@pytest.mark.asyncio
async def test_hermes_client_includes_channel_hint_only_when_supplied(settings):
    hermes = HermesClient(settings)
    try:
        plain = hermes._build_input("你好", None, None)
        assert plain == "你好"
        with_hint = hermes._build_input("你好", None, None, channel_hint=TALARIA_CHANNEL_HINT)
        assert isinstance(with_hint, str)
        assert with_hint.startswith(TALARIA_CHANNEL_HINT)
        assert with_hint.endswith("你好")
    finally:
        await hermes.close()


@pytest.mark.asyncio
async def test_regular_turn_extracts_inline_openui_and_supports_interaction(
    app, client, auth_headers
):
    services = app.state.services
    reply_md = (
        "检查完了，当前负载如下：\n\n"
        "```openui\n"
        'root = Card([Title("服务器状态"), Metric("CPU", "38%", "正常"), '
        'ChoiceList("action", [Choice("restart", "立即重启"), Choice("later", "稍后再说")], multi: false), '
        'ActionButtons([Action("confirm", "确认", style: "primary")])])\n'
        "```\n\n"
        "选好后我马上帮你处理。"
    )
    replies = [reply_md, "好的，已按你的选择执行。"]

    class OpenUIHermes:
        async def stream_turn(self, text, **kwargs):
            content = replies.pop(0)
            yield HermesEvent(kind="completed", text=content, response_id="r-ui")

        async def close(self):
            pass

    services.hermes = OpenUIHermes()

    turn_resp = await client.post("/api/v1/turns", headers=auth_headers, json={"text": "看看状态"})
    assert turn_resp.status_code == 202
    turn_id = turn_resp.json()["turn_id"]
    await _wait_turn(services, turn_id)

    status = (await client.get(f"/api/v1/turns/{turn_id}", headers=auth_headers)).json()
    result_msg = status["result"]
    assert result_msg["content_md"] == "检查完了，当前负载如下：\n\n选好后我马上帮你处理。"
    assert "```openui" not in result_msg["content_md"]
    assert result_msg["openui_dsl"] is not None
    assert 'ChoiceList("action"' in result_msg["openui_dsl"]
    assert [b["type"] for b in result_msg["content_blocks"]] == ["markdown", "openui", "markdown"]

    # Interactions against a regular turn's inline OpenUI message resolve DSL metadata cleanly.
    inter = await client.post(
        "/api/v1/interactions",
        headers=auth_headers,
        json={
            "card_id": f"message-{result_msg['id']}",
            "message_id": result_msg["id"],
            "action_id": "confirm",
            "payload": {"choices": {"action": ["restart"]}},
        },
    )
    assert inter.status_code == 201
    inter_data = inter.json()
    await _wait_turn(services, inter_data["turn_id"])
    receipt_msg = inter_data["message"]
    assert receipt_msg["source_type"] == "interaction"
    assert "立即重启" in receipt_msg["content_md"]
    assert receipt_msg["interaction"]["card_title"] == "服务器状态"


@pytest.mark.asyncio
async def test_pure_openui_card_turn_sets_clean_notification_body(app, client, auth_headers):
    services = app.state.services

    class CardOnlyHermes:
        async def stream_turn(self, text, **kwargs):
            yield HermesEvent(
                kind="completed",
                text='```openui\nroot = Card([Title("磁盘告警"), Metric("已用", "92%")])\n```',
                response_id="r-pure",
            )

        async def close(self):
            pass

    services.hermes = CardOnlyHermes()
    turn_resp = await client.post("/api/v1/turns", headers=auth_headers, json={"text": "查磁盘"})
    assert turn_resp.status_code == 202
    turn_id = turn_resp.json()["turn_id"]
    await _wait_turn(services, turn_id)

    status = (await client.get(f"/api/v1/turns/{turn_id}", headers=auth_headers)).json()
    assert status["result"]["content_md"] == ""
    assert status["result"]["content_blocks"] == [
        {"type": "openui", "dsl": 'root = Card([Title("磁盘告警"), Metric("已用", "92%")])'}
    ]
    events = await services.repo.list_events()
    chat_events = [e for e in events if e.type == "chat.message" and e.payload.get("status") == "completed"]
    assert chat_events[-1].notify["body"] == "磁盘告警"


@pytest.mark.asyncio
async def test_database_migrates_legacy_messages_without_content_blocks_column(tmp_path):
    db_path = tmp_path / "legacy.db"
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
            """
        )
        await conn.commit()

    db = Database(db_path)
    await db.connect()
    try:
        cols = {row["name"] for row in await db.fetchall("PRAGMA table_info(messages)")}
        assert "content_blocks_json" in cols
    finally:
        await db.close()


def test_markdown_examples_spacing_and_truncated_cards():
    example = "    代码\n换行  \n下一行\n~~~~markdown\n```openui\n\n\n示例\n```\n~~~~"
    result = extract_inline_openui(example + '\n```openui\nbox = Card([Title("指标")])')
    assert result.content_md == example
    assert result.openui_dsl.startswith("root = box\n")
    assert result.card_title == "指标"
    for ending in ("", "\n```\n尾段"):
        broken = extract_inline_openui('上文\n```OPENUI\nroot = Card([Text("残缺' + ending)
        assert broken.openui_dsl is None
        assert "root" not in broken.content_md
        assert "上文" in broken.content_md
        if ending:
            assert broken.content_md.endswith("尾段")


@pytest.mark.asyncio
@pytest.mark.parametrize("terminal", ["cancelled", "failed"])
async def test_interrupted_turn_never_persists_partial_dsl_or_active_actions(app, terminal):
    class Interrupted:
        async def stream_turn(self, *args, **kwargs):
            yield HermesEvent(kind="delta", text='保留正文\n```openui\nroot = ActionButtons([Action("a","执行")])')
            yield HermesEvent(kind=terminal, error="interrupted")

        async def close(self):
            pass

    svc = app.state.services
    svc.hermes = Interrupted()
    tid = (await svc.chat.submit("test"))["turn_id"]
    await _wait_turn(svc, tid)
    status = await svc.chat.status(tid)
    assert status["status"] == terminal
    assert "保留正文" in status["result"]["content_md"]
    assert "ActionButtons" not in status["result"]["content_md"]
    assert status["result"]["openui_dsl"] is None


def test_inline_comments_and_spaced_calls_keep_referenced_controls():
    result = extract_inline_openui(
        '```openui\nroot = Card ([title, actions]) // main\n'
        'title = Title("询问") # heading\nactions = ActionButtons ([Action("a", "选项")])\n```'
    )
    assert result.card_title == "询问"
    assert parse_openui_metadata(result.openui_dsl).actions == {"a": "选项"}


@pytest.mark.parametrize("root", ["missing", "root", "Card([]) trailing", "null", ""])
def test_bad_root_never_promotes_an_unreferenced_action(root):
    result = extract_inline_openui(
        f'```openui\nroot = {root}\nactions = ActionButtons([Action("a", "执行")])\n```'
    )
    assert result.openui_dsl is None
    assert result.content_md == "[卡片内容不完整]"
