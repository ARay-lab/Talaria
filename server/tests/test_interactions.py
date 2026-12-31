from __future__ import annotations

from conftest import use_fake_acp
import json
import sqlite3

import pytest
from talaria_server.db.database import Database
from talaria_server.db.repository import Repository
from talaria_server.interactions import build_interaction_receipt, parse_openui_metadata
from test_messages_api import FakeHermes, happy_events


async def _collect(app, tid: int):
    return [f async for f in app.state.services.chat.stream(tid)]


@pytest.mark.asyncio
async def test_action_button_receipt_splits_readable_message_and_structured_hermes_input(
    app, client, auth_headers
):
    fake = FakeHermes(events=happy_events())
    svc = app.state.services
    use_fake_acp(svc, fake)
    dsl = (
        'root = Card([Title("确认重启？"), '
        'ActionButtons([Action("restart", "重启服务", style: "primary"), Action("ignore", "忽略")])])'
    )
    card, _ = await svc.publish_proactive_message("Jellyfin 似乎卡住了", openui_dsl=dsl)

    res = await client.post(
        "/api/v1/interactions",
        headers=auth_headers,
        json={
            "card_id": f"message-{card['id']}",
            "message_id": card["id"],
            "action_id": "restart",
            "payload": {
                "card_id": f"message-{card['id']}",
                "message_id": card["id"],
                "card_title": "确认重启？",
                "action_id": "restart",
                "action_label": "重启服务",
            },
        },
    )
    assert res.status_code == 201
    data = res.json()
    await _collect(app, data["turn_id"])

    # Stored user message content_md must be clean human-readable text without raw JSON.
    user_msg = data["message"]
    assert user_msg["source_type"] == "interaction"
    assert user_msg["content_md"] == "重启服务"
    assert "{" not in user_msg["content_md"]
    assert user_msg["interaction"]["action_id"] == "restart"
    assert user_msg["interaction"]["action_label"] == "重启服务"
    assert user_msg["interaction"]["card_title"] == "确认重启？"

    # Message list API returns the same structured interaction metadata.
    history = (await client.get("/api/v1/messages", headers=auth_headers)).json()["messages"]
    stored_user = next(m for m in history if m["id"] == user_msg["id"])
    assert stored_user["content_md"] == "重启服务"
    assert stored_user["interaction"]["action_label"] == "重启服务"
    assert stored_user["interaction"]["card_id"] == f"message-{card['id']}"

    # Hermes receives structured JSON + readable summary + original card context.
    assert len(fake.calls) == 1
    hermes_input = fake.calls[0]["text"]
    assert "确认重启？" in hermes_input
    assert "Jellyfin 似乎卡住了" in hermes_input
    assert "重启服务" in hermes_input
    assert f'"card_id": "message-{card["id"]}"' in hermes_input
    assert '"action_id": "restart"' in hermes_input


@pytest.mark.asyncio
async def test_combined_choices_and_button_receipt_with_client_labels(app, client, auth_headers):
    fake = FakeHermes(events=happy_events())
    svc = app.state.services
    use_fake_acp(svc, fake)
    dsl = (
        'root = Card([Title("清理日志"), Text("清理范围"), '
        'ChoiceList("scope", [Choice("m1", "访问日志"), Choice("m2", "错误日志"), Choice("m3", "调试日志")], multi: true), '
        'ActionButtons([Action("del_c", "确认删除", style: "danger")])])'
    )
    card, _ = await svc.publish_proactive_message("磁盘占用偏高", openui_dsl=dsl)

    res = await client.post(
        "/api/v1/interactions",
        headers=auth_headers,
        json={
            "card_id": f"message-{card['id']}",
            "message_id": card["id"],
            "action_id": "del_c",
            "payload": {
                "card_id": f"message-{card['id']}",
                "message_id": card["id"],
                "card_title": "清理日志",
                "choices": {"scope": ["m1", "m3"]},
                "choice_details": [
                    {
                        "id": "scope",
                        "title": "清理范围",
                        "multi": True,
                        "selected": [
                            {"value": "m1", "label": "访问日志"},
                            {"value": "m3", "label": "调试日志"},
                        ],
                        "values": ["m1", "m3"],
                        "labels": ["访问日志", "调试日志"],
                    }
                ],
                "action_id": "del_c",
                "action_label": "确认删除",
            },
        },
    )
    assert res.status_code == 201
    data = res.json()
    await _collect(app, data["turn_id"])

    msg = data["message"]
    assert msg["content_md"] == "清理范围：访问日志、调试日志\n操作：确认删除"
    assert "del_c" not in msg["content_md"]
    assert "m1" not in msg["content_md"]
    assert "{" not in msg["content_md"]
    assert msg["interaction"]["choices"][0]["labels"] == ["访问日志", "调试日志"]
    assert msg["interaction"]["choices"][0]["title"] == "清理范围"

    hermes_input = fake.calls[0]["text"]
    assert "del_c" in hermes_input
    assert "m1" in hermes_input and "m3" in hermes_input
    assert "访问日志" in hermes_input and "调试日志" in hermes_input


@pytest.mark.asyncio
async def test_legacy_client_without_labels_falls_back_to_source_openui_dsl(
    app, client, auth_headers
):
    fake = FakeHermes(events=happy_events())
    svc = app.state.services
    use_fake_acp(svc, fake)
    dsl = (
        'opts = [Choice("a1", "立即执行"), Choice("a2", "今晚十点")]\n'
        'root = Card([Title("备份计划"), '
        'ChoiceList("schedule", opts, multi: false), '
        'ActionButtons([Action("apply_now", "应用计划", style: "primary")])])'
    )
    card, _ = await svc.publish_proactive_message("请选择备份时间", openui_dsl=dsl)

    # Old client only sends internal IDs, no action_label / choice_details / card_title.
    res = await client.post(
        "/api/v1/interactions",
        headers=auth_headers,
        json={
            "card_id": f"message-{card['id']}",
            "message_id": card["id"],
            "action_id": "apply_now",
            "payload": {"choices": {"schedule": ["a1"]}},
        },
    )
    assert res.status_code == 201
    data = res.json()
    await _collect(app, data["turn_id"])

    msg = data["message"]
    assert msg["content_md"] == "立即执行\n操作：应用计划"
    assert msg["interaction"]["card_title"] == "备份计划"
    assert msg["interaction"]["action_label"] == "应用计划"
    assert msg["interaction"]["choices"][0]["labels"] == ["立即执行"]
    assert "a1" in fake.calls[0]["text"]
    assert "apply_now" in fake.calls[0]["text"]


@pytest.mark.asyncio
async def test_quick_form_on_feed_item_with_and_without_client_labels(app, client, auth_headers):
    fake = FakeHermes(events=happy_events())
    svc = app.state.services
    use_fake_acp(svc, fake)
    dsl = (
        'root = Card([Title("服务反馈"), '
        'QuickForm([Field("service", "服务名"), Field("note", "备注")], submit_label: "发送")])'
    )
    feed, _ = await svc.publish_feed(title="每周巡检", summary="发现一项异常", openui_dsl=dsl)

    res = await client.post(
        "/api/v1/interactions",
        headers=auth_headers,
        json={
            "card_id": f"feed-{feed['id']}",
            "feed_item_id": feed["id"],
            "action_id": "submit",
            "payload": {"values": {"service": "Jellyfin", "note": "重启一下"}},
        },
    )
    assert res.status_code == 201
    data = res.json()
    await _collect(app, data["turn_id"])

    msg = data["message"]
    assert msg["content_md"] == "服务名：Jellyfin\n备注：重启一下\n操作：发送"
    assert msg["interaction"]["feed_item_id"] == feed["id"]
    assert msg["interaction"]["fields"] == [
        {"name": "service", "label": "服务名", "value": "Jellyfin"},
        {"name": "note", "label": "备注", "value": "重启一下"},
    ]
    hermes_input = fake.calls[0]["text"]
    assert f'"feed_item_id": {feed["id"]}' in hermes_input
    assert "Jellyfin" in hermes_input
    assert "重启一下" in hermes_input


@pytest.mark.asyncio
async def test_database_migration_adds_interaction_json_and_reads_legacy_joined_interaction(
    tmp_path,
):
    db_path = tmp_path / "legacy.db"
    raw = sqlite3.connect(db_path)
    raw.executescript(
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
        CREATE TABLE interactions (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            card_id TEXT NOT NULL,
            message_id INTEGER,
            feed_item_id INTEGER,
            action_id TEXT,
            payload_json TEXT NOT NULL DEFAULT '{}',
            created_at TEXT NOT NULL
        );
        CREATE TABLE turns (
            turn_id INTEGER PRIMARY KEY REFERENCES messages(id),
            request_id TEXT NOT NULL UNIQUE,
            status TEXT NOT NULL,
            response_id TEXT,
            result_id INTEGER REFERENCES messages(id),
            interaction_id INTEGER REFERENCES interactions(id),
            card_id TEXT UNIQUE
        );
        INSERT INTO context_segments(id, external_id, status, created_at)
        VALUES (1, 'seg-1', 'active', '2026-12-01T00:00:00.000Z');
        INSERT INTO messages(id, segment_id, role, content_md, source_type, created_at)
        VALUES (
            10,
            1,
            'user',
            '卡片回复 · 选择操作\n\n{"card_id": "message-1", "message_id": 1, "action_id": "del_c", "payload": {"choices": {"items": ["m1", "m3"]}}}',
            'interaction',
            '2026-12-01T00:01:00.000Z'
        );
        INSERT INTO interactions(id, card_id, message_id, feed_item_id, action_id, payload_json, created_at)
        VALUES (
            7,
            'message-1',
            1,
            NULL,
            'del_c',
            '{"choices": {"items": ["m1", "m3"]}}',
            '2026-12-01T00:01:00.000Z'
        );
        INSERT INTO turns(turn_id, request_id, status, interaction_id, card_id)
        VALUES (10, 'req-legacy', 'completed', 7, 'message-1');
        """
    )
    raw.commit()
    raw.close()

    # Connect twice to verify idempotency of migration.
    for _ in range(2):
        db = Database(db_path)
        await db.connect()
        try:
            cols = {
                row["name"]
                for row in await db.fetchall("PRAGMA table_info(messages)")
            }
            assert "interaction_json" in cols
            repo = Repository(db)
            msgs = await repo.list_messages()
            assert len(msgs) == 1
            legacy_msg = msgs[0]
            assert legacy_msg["source_type"] == "interaction"
            assert legacy_msg["interaction"]["id"] == 7
            assert legacy_msg["interaction"]["action_id"] == "del_c"
            assert legacy_msg["interaction"]["payload"]["choices"]["items"] == ["m1", "m3"]
        finally:
            await db.close()


def test_parse_openui_metadata_handles_multiple_choice_lists_and_malformed_dsl():
    dsl = (
        'root = Card([\n'
        '  Title("点餐"),\n'
        '  Text("主食："),\n'
        '  ChoiceList("main", [Choice("rice", "米饭"), Choice("noodle", "面条")]),\n'
        '  ChoiceList("side", [Choice("egg", "鸡蛋"), Choice("soup", "例汤")], multi: true, title: "配菜"),\n'
        '  ActionButtons([Action("order", "确认下单")])\n'
        '])'
    )
    meta = parse_openui_metadata(dsl)
    assert meta.card_title == "点餐"
    assert meta.choices["main"].title == "主食"
    assert meta.choices["side"].title == "配菜"
    assert meta.actions["order"] == "确认下单"

    # Malformed DSL never raises.
    bad = parse_openui_metadata("root = Card([unterminated")
    assert bad.card_title is None

    # Graceful degradation when source has no openui_dsl.
    content, hermes, receipt = build_interaction_receipt(
        {
            "card_id": "message-9",
            "message_id": 9,
            "feed_item_id": None,
            "action_id": "del_c",
            "payload": {"choices": {"items": ["m1", "m3"]}},
        },
        {"content_md": "清理旧缓存"},
    )
    assert content == "m1、m3\n操作：del_c"
    assert receipt["context_summary"] == "清理旧缓存"
    assert json.dumps({"items": ["m1", "m3"]}) in hermes


@pytest.mark.parametrize("source_type", ["message", "feed"])
async def test_history_recovers_labels_from_original_card(app, client, auth_headers, source_type):
    svc = app.state.services
    use_fake_acp(svc, FakeHermes(events=happy_events()))
    dsl = (
        'root = Card([ChoiceList("main", [Choice("rice", "米饭")]), '
        'ActionButtons([Action("submit", "确认下单")])])'
    )
    if source_type == "message":
        card, _ = await svc.publish_proactive_message("点餐", openui_dsl=dsl)
        source = {"message_id": card["id"]}
    else:
        card, _ = await svc.publish_feed(title="点餐", summary="午餐", openui_dsl=dsl)
        source = {"feed_item_id": card["id"]}
    action = {
        **source,
        "card_id": f"{source_type}-{card['id']}",
        "action_id": "submit",
        "payload": {"choices": {"main": ["rice"]}},
    }
    res = await client.post("/api/v1/interactions", headers=auth_headers, json=action)
    assert res.status_code == 201
    turn = res.json()
    await _collect(app, turn["turn_id"])
    mid = turn["message"]["id"]
    expected = "米饭\n操作：确认下单"
    assert turn["message"]["content_md"] == expected

    legacy = "卡片回复 · 点餐\n\n" + json.dumps(action)
    async with svc.repo.db.transaction() as conn:
        await conn.execute(
            "UPDATE messages SET interaction_json=NULL, content_md=? WHERE id=?", (legacy, mid)
        )
    for message in (
        await svc.repo.get_message(mid),
        (await svc.repo.list_messages(after_id=mid - 1, limit=1))[0],
        next(m for m in await svc.repo.list_messages() if m["id"] == mid),
    ):
        assert message["content_md"] == expected
        assert message["interaction"]["id"] == turn["interaction_id"]
        assert message["interaction"]["context_summary"] == "点餐"
        assert message["interaction"]["choices"][0]["labels"] == ["米饭"]
        assert message["interaction"]["action_label"] == "确认下单"
    row = await svc.repo.db.fetchone("SELECT * FROM messages WHERE id=?", (mid,))
    assert row["interaction_json"] is None and row["content_md"] == legacy


def test_receipt_and_hermes_use_submitted_values_over_stale_details():
    payload = {
        "choices": {"main": ["rice"]},
        "choice_details": [
            {"id": "main", "selected": [{"value": "soup", "label": "例汤"}]},
            {"id": "extra", "values": ["ghost"]},
        ],
        "values": {"note": "少盐"},
        "form_fields": [
            {"name": "note", "label": "备注", "value": "多盐"},
            {"name": "extra", "value": "ghost"},
        ],
    }
    source = {"openui_dsl": 'root = ChoiceList("main", [Choice("rice", "米饭")])'}
    action = {"action_id": "submit", "payload": payload}
    text, hermes, meta = build_interaction_receipt(action, source)
    assert text == "米饭\n备注：少盐"
    assert meta["payload"] == payload
    assert all(value not in hermes for value in ("例汤", "多盐", "ghost", "soup"))
    payload.update(choices={}, values={})
    assert build_interaction_receipt(action, source)[0] == "提交"
    del payload["choices"], payload["values"]
    assert "例汤" in build_interaction_receipt(action, source)[0]


@pytest.mark.parametrize(("values", "summary"), [
    (["a"], "清淡"),
    ([" a "], "浓郁"),
    (["a", " a ", "a"], "清淡、浓郁"),
    ([""], "不指定"),
    ([], "提交"),
])
def test_choice_identity_is_exact(values, summary):
    source = {"openui_dsl": (
        'root = Card([ChoiceList(" taste ", [Choice("a","清淡"), Choice(" a ","浓郁"), '
        'Choice("","不指定")], multi:true), ChoiceList("taste", [Choice("a","其他")])])'
    )}
    payload = {"choices": {" taste ": values, "taste": []}}
    text, hermes, meta = build_interaction_receipt({"action_id": "submit", "payload": payload}, source)
    assert text == summary
    assert f"用户选择摘要:\n{summary}\n\n" in hermes
    assert [group["id"] for group in meta["choices"]] == ([" taste "] if values else [])
    if values:
        assert meta["choices"][0]["values"] == list(dict.fromkeys(values))


def test_empty_choice_label_without_source():
    payload = {
        "choices": {"": [""]},
        "choice_details": [{"id": "", "selected": [{"value": "", "label": "不指定"}]}],
    }
    text, _, meta = build_interaction_receipt({"action_id": "submit", "payload": payload})
    assert text == "不指定"
    assert meta["choices"][0]["values"] == [""]


@pytest.mark.parametrize(("payload", "expected"), [
    ({"values": {"address": "上海"}}, "保存地址"),
    ({"values": {"note": "明天"}}, "发送备注"),
    ({"values": {"shared": "明天"}}, "提交"),
    ({"values": {"address": "上海", "note": "明天"}}, "提交"),
    ({"values": {}}, "提交"),
    ({}, "提交"),
    ({"action_id": "submit", "values": {"address": "上海"}}, "发送通知"),
    ({"action_label": "发送备注", "values": {"shared": "明天"}}, "发送备注"),
])
def test_legacy_submit_resolves_only_unambiguous_sources(payload, expected):
    source = {"openui_dsl": (
        'root = Card([QuickForm([Field("address","地址"), Field("shared","时间")],"保存地址"), '
        'QuickForm([Field("note","备注"), Field("shared","时间")],"发送备注"), '
        'ActionButtons([Action("submit","发送通知")])])'
    )}
    text, hermes, meta = build_interaction_receipt({"action_id": "submit", "payload": payload}, source)
    assert meta["action_label"] == expected
    assert f"用户选择摘要:\n{text}\n\n" in hermes
    if expected == "提交":
        assert "操作：" not in text
    else:
        assert expected in text
