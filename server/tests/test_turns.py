import asyncio
import base64
import json

import httpx
from talaria_server.hermes.client import HermesClient
from talaria_server.hermes.parser import HermesEvent, iter_hermes_events
from test_messages_api import FakeHermes, happy_events


async def collect(app, tid):
    return [f async for f in app.state.services.chat.stream(tid)]


async def test_mixed_attachments_and_share_destinations(app, settings, client, auth_headers):
    requests = []

    def handler(request):
        requests.append(json.loads(request.content))
        return httpx.Response(200, text='data: {"type":"response.completed","response":{"id":"r1"}}\n\n')

    hermes = HermesClient(settings, transport=httpx.MockTransport(handler))
    app.state.services.hermes = hermes
    png = b"\x89PNG\r\n\x1a\npayload"
    ids = []
    for file in [("demo.png", png, "image/png"), ("demo.md", b"sentinel-123", "text/plain")]:
        response = await client.post("/api/v1/attachments", files={"file": file}, headers=auth_headers)
        ids.append(response.json()["id"])
    for target in ("chat", "feed", "space"):
        r = await client.post(
            "/api/v1/share",
            headers=auth_headers,
            json={"target": target, "attachment_ids": ids, "text": "read"},
        )
        assert r.status_code == 202
        data = r.json()
        if target == "chat":
            await collect(app, data["turn_id"])
            items = data["message"]["attachments"]
        elif target == "feed":
            items = data["feed_item"]["media"]
        else:
            inbox = await client.get("/api/v1/spaces/inbox", headers=auth_headers)
            items = inbox.json()["entries"][0]["attachments"]
        assert [item["id"] for item in items] == ids
        assert all("path" not in item and item["url"].endswith(item["id"]) for item in items)
    assert len(requests) == 1
    content = requests[0]["input"][0]["content"]
    assert "sentinel-123" in content[0]["text"] and "[附件:" not in content[0]["text"]
    assert base64.b64decode(content[1]["image_url"].split(",")[1]) == png
    history = await client.get("/api/v1/messages", headers=auth_headers)
    assert "path" not in history.json()["messages"][0]["attachments"][0]


async def test_card_commit_opens_one_turn_even_if_double_clicked(app, client, auth_headers):
    fake = FakeHermes(events=happy_events())
    svc = app.state.services
    svc.hermes = fake
    card, _ = await svc.publish_proactive_message("choose")
    post = {
        "card_id": "message-1",
        "message_id": card["id"],
        "action_id": "submit_all",
        "payload": {"choices": {"main": ["rice"], "side": ["soup", "egg"]}},
    }

    async def submit():
        return (await client.post("/api/v1/interactions", headers=auth_headers, json=post)).json()

    one, two = await asyncio.gather(submit(), submit())
    assert one["turn_id"] == two["turn_id"]
    await collect(app, one["turn_id"])
    assert len(fake.calls) == 1
    assert all(x in fake.calls[0]["text"] for x in ("rice", "soup", "egg", "submit_all"))
    assert (await client.get("/api/v1/messages", headers=auth_headers)).json()["submitted_cards"] == [
        "message-1"
    ]


async def test_response_incomplete_does_not_mean_success():
    async def lines():
        for line in (
            'data: {"type":"response.created","response":{"id":"abc"}}',
            "",
            'data: {"type":"response.incomplete","response":{"id":"abc","status":"incomplete"}}',
            "",
        ):
            yield line

    events = [e async for e in iter_hermes_events(lines())]
    assert [e.kind for e in events] == ["created", "failed"]
    assert events[0].response_id == "abc"


async def test_proactive_messages_injected_once_into_next_turn_context(
    app, settings, client, auth_headers
):
    requests = []

    def handler(request):
        requests.append(json.loads(request.content))
        return httpx.Response(
            200,
            headers={"content-type": "text/event-stream"},
            content=(
                'data: {"type":"response.completed","response":{"id":"r_p1","status":"completed",'
                '"output":[{"type":"message","content":[{"type":"output_text","text":"好的，已补充链接"}]}]}}\n\n'
            ).encode(),
        )

    svc = app.state.services
    svc.hermes = HermesClient(settings, transport=httpx.MockTransport(handler))

    await svc.publish_proactive_message("GitHub 热点日报：Thysrael/Horizon")
    await svc.publish_proactive_message("提醒：15 分钟后开会")

    first = await client.post(
        "/api/v1/turns",
        headers=auth_headers,
        json={"text": "这个github热点没有链接啊"},
    )
    assert first.status_code == 202
    first_data = first.json()
    assert first_data["message"]["content_md"] == "这个github热点没有链接啊"
    await collect(app, first_data["turn_id"])

    assert len(requests) == 1
    first_input = requests[0]["input"]
    assert "[系统主动推送，非用户发言" in first_input
    assert "GitHub 热点日报：Thysrael/Horizon" in first_input
    assert "提醒：15 分钟后开会" in first_input
    assert first_input.index("GitHub 热点日报") < first_input.index("提醒：15 分钟后开会")
    assert first_input.endswith("这个github热点没有链接啊")

    # Next turn must not repeat already-consumed proactive messages.
    second = await client.post(
        "/api/v1/turns",
        headers=auth_headers,
        json={"text": "谢谢，收到了"},
    )
    assert second.status_code == 202
    await collect(app, second.json()["turn_id"])
    assert len(requests) == 2
    assert "[系统主动推送，非用户发言" not in requests[1]["input"]
    assert requests[1]["input"] == "谢谢，收到了"

    # Stored user messages remain unmodified original text and do not leak internal column.
    history = (await client.get("/api/v1/messages", headers=auth_headers)).json()["messages"]
    user_msgs = [m for m in history if m["role"] == "user"]
    assert [m["content_md"] for m in user_msgs] == ["这个github热点没有链接啊", "谢谢，收到了"]
    assert all("context_consumed_at" not in m for m in history)


async def test_hermes_reverse_sync_imports_only_matching_session_without_duplicates(
    app, settings, client, auth_headers
):
    svc = app.state.services
    segment = await svc.repo.get_or_create_active_segment()
    conv_id = f"talaria-{segment['external_id']}"

    remote_messages = [
        {"id": "hm-1", "role": "user", "content": "来自 Talaria 的第一句"},
        {"id": "hm-2", "role": "assistant", "response_id": "r_s1", "content": "Talaria 回复第一句"},
        {"id": "hm-tool", "role": "tool", "content": "tool output should be ignored"},
        {"id": "hm-3", "role": "user", "content": "在 Hermes 侧继续追问"},
        {
            "id": "hm-4",
            "role": "assistant",
            "content": [{"type": "output_text", "text": "Hermes 侧给出的续聊回答"}],
        },
    ]

    def handler(request):
        if request.url.path == "/v1/responses":
            return httpx.Response(
                200,
                headers={"content-type": "text/event-stream"},
                content=(
                    'data: {"type":"response.completed","response":{"id":"r_s1","status":"completed",'
                    '"output":[{"type":"message","content":[{"type":"output_text","text":"Talaria 回复第一句"}]}]}}\n\n'
                ).encode(),
            )
        if request.url.path == "/api/sessions":
            return httpx.Response(
                200,
                json={
                    "sessions": [
                        {"id": "unrelated-sess", "conversation": "other-channel-999"},
                        {"id": "hermes-sess-42", "conversation": conv_id},
                    ]
                },
            )
        if request.url.path == "/api/sessions/hermes-sess-42/messages":
            return httpx.Response(200, json={"messages": remote_messages})
        if request.url.path == "/api/sessions/unrelated-sess/messages":
            return httpx.Response(
                200,
                json={"messages": [{"id": "other-1", "role": "user", "content": "绝不能串会话"}]},
            )
        return httpx.Response(404)

    svc.hermes = HermesClient(settings, transport=httpx.MockTransport(handler))

    # 1. Send one normal turn from Talaria.
    turn_resp = await client.post(
        "/api/v1/turns",
        headers=auth_headers,
        json={"text": "来自 Talaria 的第一句"},
    )
    assert turn_resp.status_code == 202
    await collect(app, turn_resp.json()["turn_id"])

    # 2. Refresh timeline: should import only the two new Hermes-side messages.
    first_refresh = (await client.get("/api/v1/messages", headers=auth_headers)).json()["messages"]
    assert [(m["role"], m["content_md"]) for m in first_refresh] == [
        ("user", "来自 Talaria 的第一句"),
        ("assistant", "Talaria 回复第一句"),
        ("user", "在 Hermes 侧继续追问"),
        ("assistant", "Hermes 侧给出的续聊回答"),
    ]
    assert [m["source_type"] for m in first_refresh[2:]] == ["hermes", "hermes"]

    # 3. Second refresh is idempotent and never duplicates or pulls unrelated sessions.
    second_refresh = (await client.get("/api/v1/messages", headers=auth_headers)).json()["messages"]
    assert len(second_refresh) == 4
    assert all("绝不能串会话" not in m["content_md"] for m in second_refresh)


async def test_proactive_not_consumed_on_upstream_failure_or_budget_overflow(
    app, settings, client, auth_headers
):
    requests = []
    mode = {"fail": True}

    def handler(request):
        requests.append(json.loads(request.content))
        if mode["fail"]:
            return httpx.Response(
                200,
                headers={"content-type": "text/event-stream"},
                content=(
                    'data: {"type":"response.created","response":{"id":"r_fail"}}\n\n'
                    'data: {"type":"response.failed","response":{"id":"r_fail","error":{"message":"upstream boom"}}}\n\n'
                ).encode(),
            )
        return httpx.Response(
            200,
            headers={"content-type": "text/event-stream"},
            content=(
                'data: {"type":"response.completed","response":{"id":"r_ok","status":"completed",'
                '"output":[{"type":"message","content":[{"type":"output_text","text":"done"}]}]}}\n\n'
            ).encode(),
        )

    svc = app.state.services
    svc.hermes = HermesClient(settings, transport=httpx.MockTransport(handler))

    # 1. Failed turn must NOT consume the proactive message.
    await svc.publish_proactive_message("PUSH_MUST_SURVIVE_FAILURE")
    r1 = await client.post("/api/v1/turns", headers=auth_headers, json={"text": "try 1"})
    await collect(app, r1.json()["turn_id"])
    assert "PUSH_MUST_SURVIVE_FAILURE" in requests[0]["input"]

    mode["fail"] = False
    r2 = await client.post("/api/v1/turns", headers=auth_headers, json={"text": "try 2"})
    await collect(app, r2.json()["turn_id"])
    assert "PUSH_MUST_SURVIVE_FAILURE" in requests[1]["input"]

    # 2. Messages excluded by the 8000-char budget must remain unconsumed for the next turn.
    await svc.publish_proactive_message("A" * 4000)
    await svc.publish_proactive_message("B" * 4000)
    await svc.publish_proactive_message("LATEST_OVER_BUDGET")

    r3 = await client.post("/api/v1/turns", headers=auth_headers, json={"text": "turn 3"})
    await collect(app, r3.json()["turn_id"])
    assert "LATEST_OVER_BUDGET" not in requests[2]["input"]

    r4 = await client.post("/api/v1/turns", headers=auth_headers, json={"text": "turn 4"})
    await collect(app, r4.json()["turn_id"])
    assert "LATEST_OVER_BUDGET" in requests[3]["input"]


async def test_hermes_reverse_sync_strict_isolation_attachments_and_idless_window(
    app, settings, client, auth_headers
):
    svc = app.state.services
    segment = await svc.repo.get_or_create_active_segment()
    conv_id = f"talaria-{segment['external_id']}"

    state = {
        "sessions": [
            {"id": "bad", "conversation": "foreign", "session_key": conv_id},
            {"id": "good", "conversation": conv_id},
        ],
        "good_messages": [],
    }

    def handler(request):
        if request.url.path == "/v1/responses":
            body = json.loads(request.content)
            state["good_messages"].append({"id": "u-att", "role": "user", "content": body["input"]})
            state["good_messages"].append({"id": "a-att", "role": "assistant", "content": "已读附件"})
            return httpx.Response(
                200,
                headers={"content-type": "text/event-stream"},
                content=(
                    'data: {"type":"response.completed","response":{"id":"r_att","status":"completed",'
                    '"output":[{"type":"message","content":[{"type":"output_text","text":"已读附件"}]}]}}\n\n'
                ).encode(),
            )
        if request.url.path == "/api/sessions":
            return httpx.Response(200, json={"sessions": state["sessions"]})
        if request.url.path == "/api/sessions/bad/messages":
            return httpx.Response(200, json={"messages": [{"id": "f1", "role": "user", "content": "FOREIGN"}]})
        if request.url.path == "/api/sessions/good/messages":
            return httpx.Response(200, json={"messages": state["good_messages"]})
        return httpx.Response(404)

    svc.hermes = HermesClient(settings, transport=httpx.MockTransport(handler))

    # Upload text attachment and send a turn; echoed input with attachment wrapper must dedup.
    att = await client.post(
        "/api/v1/attachments",
        files={"file": ("demo.md", b"attachment body", "text/plain")},
        headers=auth_headers,
    )
    att_id = att.json()["id"]
    turn_resp = await client.post(
        "/api/v1/turns",
        headers=auth_headers,
        json={"text": "reply with file", "attachment_ids": [att_id]},
    )
    await collect(app, turn_resp.json()["turn_id"])

    # Add ID-less messages [A, B] plus one message explicitly tagged with a foreign conversation.
    state["good_messages"].extend(
        [
            {"role": "user", "content": "A"},
            {"role": "assistant", "content": "B"},
            {"id": "x-foreign", "role": "user", "conversation": "other-conv", "content": "SHOULD_SKIP"},
        ]
    )
    msgs1 = (await client.get("/api/v1/messages", headers=auth_headers)).json()["messages"]
    contents1 = [m["content_md"] for m in msgs1]
    assert contents1 == ["reply with file", "已读附件", "A", "B"]
    assert "FOREIGN" not in contents1 and "SHOULD_SKIP" not in contents1

    # Slide ID-less window forward to [B, C]: B overlaps as anchor, C is imported once.
    state["good_messages"] = [
        {"role": "assistant", "content": "B"},
        {"role": "user", "content": "C"},
    ]
    msgs2 = (await client.get("/api/v1/messages", headers=auth_headers)).json()["messages"]
    assert [m["content_md"] for m in msgs2] == ["reply with file", "已读附件", "A", "B", "C"]

    # If the cached session's conversation is reassigned to another value, stop importing from it.
    state["sessions"] = [{"id": "good", "conversation": "reassigned-elsewhere"}]
    state["good_messages"].append({"id": "leak-1", "role": "user", "content": "LEAKED"})
    msgs3 = (await client.get("/api/v1/messages", headers=auth_headers)).json()["messages"]
    assert "LEAKED" not in [m["content_md"] for m in msgs3]


async def test_hermes_sync_conflicting_fields_missing_cache_and_multiline_proactive_attachment(
    app, settings, client, auth_headers
):
    svc = app.state.services
    segment = await svc.repo.get_or_create_active_segment()
    conv_id = f"talaria-{segment['external_id']}"

    state = {
        "sessions_status": 200,
        "sessions": [
            {"id": "contradict", "conversation": conv_id, "conversation_id": "foreign"},
            {"id": "good", "conversation": conv_id},
        ],
        "good_messages": [],
    }

    def handler(request):
        if request.url.path == "/v1/responses":
            body = json.loads(request.content)
            state["good_messages"].append({"id": "u-multi", "role": "user", "content": body["input"]})
            state["good_messages"].append({"id": "a-multi", "role": "assistant", "content": "收到"})
            return httpx.Response(
                200,
                headers={"content-type": "text/event-stream"},
                content=(
                    'data: {"type":"response.completed","response":{"id":"r_m1","status":"completed",'
                    '"output":[{"type":"message","content":[{"type":"output_text","text":"收到"}]}]}}\n\n'
                ).encode(),
            )
        if request.url.path == "/api/sessions":
            if state["sessions_status"] != 200:
                return httpx.Response(state["sessions_status"])
            return httpx.Response(200, json={"sessions": state["sessions"]})
        if request.url.path == "/api/sessions/contradict/messages":
            return httpx.Response(200, json={"messages": [{"id": "c1", "role": "user", "content": "FOREIGN"}]})
        if request.url.path == "/api/sessions/good/messages":
            return httpx.Response(200, json={"messages": state["good_messages"]})
        return httpx.Response(404)

    svc.hermes = HermesClient(settings, transport=httpx.MockTransport(handler))

    # Multi-paragraph proactive + quote + text attachment echoed back must dedup cleanly.
    await svc.publish_proactive_message("P1\n\nP2")
    att = await client.post(
        "/api/v1/attachments",
        files={"file": ("demo.md", b"file-body", "text/plain")},
        headers=auth_headers,
    )
    turn_resp = await client.post(
        "/api/v1/turns",
        headers=auth_headers,
        json={
            "text": "final reply",
            "quote_ref": {"title": "RefTitle", "text": "RefBody"},
            "attachment_ids": [att.json()["id"]],
        },
    )
    await collect(app, turn_resp.json()["turn_id"])

    # Add a contradictory message (both conversation and conversation_id set to conflicting values).
    state["good_messages"].append(
        {
            "id": "bad-msg",
            "role": "user",
            "conversation": conv_id,
            "conversation_id": "foreign",
            "content": "BAD_MSG",
        }
    )
    msgs1 = (await client.get("/api/v1/messages", headers=auth_headers)).json()["messages"]
    assert [m["content_md"] for m in msgs1] == ["P1\n\nP2", "final reply", "收到"]

    # When /api/sessions returns 503 or omits the cached session, do not import unverified messages.
    state["good_messages"].append({"id": "unverified", "role": "user", "content": "UNVERIFIED"})
    state["sessions_status"] = 503
    msgs2 = (await client.get("/api/v1/messages", headers=auth_headers)).json()["messages"]
    assert "UNVERIFIED" not in [m["content_md"] for m in msgs2]

    state["sessions_status"] = 200
    state["sessions"] = [{"id": "other", "conversation": "other-conv"}]
    msgs3 = (await client.get("/api/v1/messages", headers=auth_headers)).json()["messages"]
    assert "UNVERIFIED" not in [m["content_md"] for m in msgs3]


async def test_proactive_consumed_when_read_timeout_recovers_as_completed(
    app, settings, client, auth_headers
):
    requests = []

    class _TimeoutAfterCreatedStream(httpx.AsyncByteStream):
        async def __aiter__(self):
            yield b'data: {"type":"response.created","response":{"id":"rid_rec"}}\n\n'
            raise httpx.ReadTimeout("simulated stream timeout")

        async def aclose(self):
            pass

    def handler(request):
        if request.method == "POST" and request.url.path == "/v1/responses":
            requests.append(json.loads(request.content))
            if len(requests) == 1:
                return httpx.Response(
                    200,
                    headers={"content-type": "text/event-stream"},
                    stream=_TimeoutAfterCreatedStream(),
                )
            return httpx.Response(
                200,
                headers={"content-type": "text/event-stream"},
                content=(
                    'data: {"type":"response.completed","response":{"id":"rid_2","status":"completed",'
                    '"output":[{"type":"message","content":[{"type":"output_text","text":"ok2"}]}]}}\n\n'
                ).encode(),
            )
        if request.method == "GET" and request.url.path == "/v1/responses/rid_rec":
            return httpx.Response(
                200,
                json={
                    "id": "rid_rec",
                    "status": "completed",
                    "output": [{"type": "message", "content": [{"type": "output_text", "text": "recovered"}]}],
                },
            )
        return httpx.Response(404)

    svc = app.state.services
    svc.hermes = HermesClient(settings, transport=httpx.MockTransport(handler))

    await svc.publish_proactive_message("PUSH_RECOVER")
    r1 = await client.post("/api/v1/turns", headers=auth_headers, json={"text": "first"})
    await collect(app, r1.json()["turn_id"])
    assert "PUSH_RECOVER" in requests[0]["input"]

    # Since recovery confirmed completed, next turn must NOT repeat PUSH_RECOVER.
    r2 = await client.post("/api/v1/turns", headers=auth_headers, json={"text": "second"})
    await collect(app, r2.json()["turn_id"])
    assert "PUSH_RECOVER" not in requests[1]["input"]


async def test_hermes_sync_proactive_same_text_sliding_repeat_and_upgrade_vs_new_id(
    app, settings, client, auth_headers
):
    svc = app.state.services
    segment = await svc.repo.get_or_create_active_segment()
    conv_id = f"talaria-{segment['external_id']}"

    remote = {"messages": []}

    def handler(request):
        if request.url.path == "/api/sessions":
            return httpx.Response(200, json={"sessions": [{"id": "s1", "conversation": conv_id}]})
        if request.url.path == "/api/sessions/s1/messages":
            return httpx.Response(200, json={"messages": remote["messages"]})
        return httpx.Response(404)

    svc.hermes = HermesClient(settings, transport=httpx.MockTransport(handler))

    # 1. Local proactive push "收到" must NOT swallow an independent Hermes assistant message "收到".
    await svc.publish_proactive_message("收到")
    remote["messages"] = [{"id": "h-ack-1", "role": "assistant", "content": "收到"}]
    msgs1 = (await client.get("/api/v1/messages", headers=auth_headers)).json()["messages"]
    assert [(m["source_type"], m["content_md"]) for m in msgs1] == [
        ("proactive", "收到"),
        ("hermes", "收到"),
    ]

    # 2. ID-less sliding window [A, B] -> [B, A] must import the new trailing A.
    remote["messages"] = [
        {"role": "user", "content": "A"},
        {"role": "assistant", "content": "B"},
    ]
    await client.get("/api/v1/messages", headers=auth_headers)
    remote["messages"] = [
        {"role": "assistant", "content": "B"},
        {"role": "user", "content": "A"},
    ]
    msgs2 = (await client.get("/api/v1/messages", headers=auth_headers)).json()["messages"]
    assert [m["content_md"] for m in msgs2[2:]] == ["A", "B", "A"]

    # 3. True in-place ID upgrade WITH strong ID anchor vs independent new ID with same text.
    remote["messages"] = [
        {"id": "anchor-y", "role": "assistant", "content": "Y"},
        {"role": "user", "content": "X"},
    ]
    await client.get("/api/v1/messages", headers=auth_headers)

    # Same position gains explicit ID alongside strong ID anchor -> true upgrade, 0 new rows.
    remote["messages"] = [
        {"id": "anchor-y", "role": "assistant", "content": "Y"},
        {"id": "x-1", "role": "user", "content": "X"},
    ]
    msgs_upgraded = (await client.get("/api/v1/messages", headers=auth_headers)).json()["messages"]
    assert [m["content_md"] for m in msgs_upgraded[5:]] == ["Y", "X"]

    # Independent new ID with the same text "X" appended after x-1 -> MUST import as a new message.
    remote["messages"] = [
        {"id": "anchor-y", "role": "assistant", "content": "Y"},
        {"id": "x-1", "role": "user", "content": "X"},
        {"id": "x-2", "role": "user", "content": "X"},
    ]
    msgs_new_id = (await client.get("/api/v1/messages", headers=auth_headers)).json()["messages"]
    assert [m["content_md"] for m in msgs_new_id[5:]] == ["Y", "X", "X"]


async def test_proactive_consumption_rolls_back_on_finish_error_and_stays_pending_on_stop(
    app, settings, client, auth_headers
):
    requests = []

    def handler(request):
        requests.append(json.loads(request.content))
        return httpx.Response(
            200,
            headers={"content-type": "text/event-stream"},
            content=(
                'data: {"type":"response.completed","response":{"id":"r_fin","status":"completed",'
                '"output":[{"type":"message","content":[{"type":"output_text","text":"done"}]}]}}\n\n'
            ).encode(),
        )

    svc = app.state.services
    svc.hermes = HermesClient(settings, transport=httpx.MockTransport(handler))

    # 1. If terminal transaction rolls back, proactive consumption must also roll back.
    await svc.publish_proactive_message("PUSH_ROLLBACK")
    original_append_event = svc.repo.append_event
    fail_once = {"armed": True}

    async def flaky_append_event(type_, payload=None, notify=None):
        if fail_once["armed"] and type_ == "chat.message" and (payload or {}).get("status") == "completed":
            fail_once["armed"] = False
            raise RuntimeError("simulated finish persistence failure")
        return await original_append_event(type_, payload, notify)

    svc.repo.append_event = flaky_append_event
    try:
        r1 = await client.post("/api/v1/turns", headers=auth_headers, json={"text": "first"})
        frames1 = await collect(app, r1.json()["turn_id"])
        assert frames1[-1]["type"] == "message.failed"
    finally:
        svc.repo.append_event = original_append_event

    # Next turn must still carry PUSH_ROLLBACK because the previous terminal tx rolled back.
    r2 = await client.post("/api/v1/turns", headers=auth_headers, json={"text": "second"})
    await collect(app, r2.json()["turn_id"])
    assert "PUSH_ROLLBACK" in requests[0]["input"]
    assert "PUSH_ROLLBACK" in requests[1]["input"]

    # 2. If stop is accepted before terminal commit, turn ends cancelled and proactive stays unconsumed.
    await svc.publish_proactive_message("PUSH_STOPPED")
    stop_gate = asyncio.Event()
    resume_gate = asyncio.Event()

    class _PausingCompletedHermes(HermesClient):
        async def stream_turn(self, text, **kwargs):
            requests.append({"input": self._build_input(text, kwargs.get("quote"), kwargs.get("attachments"), kwargs.get("proactive_context"))})
            yield HermesEvent(kind="delta", text="partial")
            stop_gate.set()
            await resume_gate.wait()
            yield HermesEvent(kind="completed", text="done", response_id="r_stop")

    svc.hermes = _PausingCompletedHermes(settings, transport=httpx.MockTransport(handler))
    r3 = await client.post("/api/v1/turns", headers=auth_headers, json={"text": "third"})
    tid3 = r3.json()["turn_id"]
    await stop_gate.wait()
    stopped = await svc.chat.stop_active(tid3)
    assert stopped is True
    resume_gate.set()
    frames3 = await collect(app, tid3)
    assert frames3[-1]["type"] == "message.cancelled"

    # Next normal turn must still receive PUSH_STOPPED.
    svc.hermes = HermesClient(settings, transport=httpx.MockTransport(handler))
    r4 = await client.post("/api/v1/turns", headers=auth_headers, json={"text": "fourth"})
    await collect(app, r4.json()["turn_id"])
    assert "PUSH_STOPPED" in requests[-1]["input"]


async def test_hermes_sync_independent_same_text_assistant_and_full_window_slide_vs_upgrade(
    app, settings, client, auth_headers
):
    svc = app.state.services
    segment = await svc.repo.get_or_create_active_segment()
    conv_id = f"talaria-{segment['external_id']}"

    remote = {"messages": []}

    def handler(request):
        if request.url.path == "/v1/responses":
            return httpx.Response(
                200,
                headers={"content-type": "text/event-stream"},
                content=(
                    'data: {"type":"response.completed","response":{"id":"resp_local_1","status":"completed",'
                    '"output":[{"type":"message","content":[{"type":"output_text","text":"收到"}]}]}}\n\n'
                ).encode(),
            )
        if request.url.path == "/api/sessions":
            return httpx.Response(200, json={"sessions": [{"id": "s1", "conversation": conv_id}]})
        if request.url.path == "/api/sessions/s1/messages":
            return httpx.Response(200, json={"messages": remote["messages"]})
        return httpx.Response(404)

    svc.hermes = HermesClient(settings, transport=httpx.MockTransport(handler))

    # 1. Talaria completes a turn with reply "收到" (unmapped so far).
    r1 = await client.post("/api/v1/turns", headers=auth_headers, json={"text": "本地提问"})
    await collect(app, r1.json()["turn_id"])

    # An independent same-text Q&A pair with new stable IDs and NO response_id must NOT be
    # swallowed by the unmapped local turn.
    remote["messages"] = [
        {"id": "ext-u-99", "role": "user", "content": "本地提问"},
        {"id": "ext-ack-99", "role": "assistant", "content": "收到"},
    ]
    msgs1 = (await client.get("/api/v1/messages", headers=auth_headers)).json()["messages"]
    assert [(m["source_type"], m["content_md"]) for m in msgs1] == [
        ("user", "本地提问"),
        ("agent", "收到"),
        ("hermes", "本地提问"),
        ("hermes", "收到"),
    ]

    # 1b. Independent same-text Q&A where user is ID-less and assistant has a new stable ID
    # (no response_id) must also be imported rather than swallowed by the unmapped local turn.
    remote["messages"] = [
        {"role": "user", "content": "本地提问"},
        {"id": "ext-ack-idless-u", "role": "assistant", "content": "收到"},
    ]
    msgs_idless = (await client.get("/api/v1/messages", headers=auth_headers)).json()["messages"]
    assert [(m["source_type"], m["content_md"]) for m in msgs_idless[4:]] == [
        ("hermes", "本地提问"),
        ("hermes", "收到"),
    ]

    # When the true Talaria turn pair (with verifiable upstream response_id) appears, it deduplicates cleanly.
    remote["messages"] = [
        {"id": "u-local-1", "role": "user", "content": "本地提问"},
        {"id": "a-local-1", "role": "assistant", "response_id": "resp_local_1", "content": "收到"},
        {"id": "ext-u-99", "role": "user", "content": "本地提问"},
        {"id": "ext-ack-99", "role": "assistant", "content": "收到"},
    ]
    msgs2 = (await client.get("/api/v1/messages", headers=auth_headers)).json()["messages"]
    assert len(msgs2) == 6

    # 2. False overlap on full-window slide: ID-less [Z, A, B] -> [A(id), B, C] has NO strong ID anchor,
    # so new A(id) and B must NOT be swallowed.
    remote["messages"] = [
        {"role": "user", "content": "Z"},
        {"role": "user", "content": "A"},
        {"role": "assistant", "content": "B"},
    ]
    await client.get("/api/v1/messages", headers=auth_headers)
    remote["messages"] = [
        {"id": "a-new", "role": "user", "content": "A"},
        {"role": "assistant", "content": "B"},
        {"role": "user", "content": "C"},
    ]
    msgs3 = (await client.get("/api/v1/messages", headers=auth_headers)).json()["messages"]
    assert [m["content_md"] for m in msgs3[6:]] == ["Z", "A", "B", "A", "B", "C"]

    # 3. True in-place upgrade WITH strong ID anchor: [a-new:A, ID-less:B, ID-less:C] -> [a-new:A, id-b:B, ID-less:C].
    remote["messages"] = [
        {"id": "a-new", "role": "user", "content": "A"},
        {"id": "id-b", "role": "assistant", "content": "B"},
        {"role": "user", "content": "C"},
    ]
    msgs4 = (await client.get("/api/v1/messages", headers=auth_headers)).json()["messages"]
    assert [m["content_md"] for m in msgs4[6:]] == ["Z", "A", "B", "A", "B", "C"]


async def test_hermes_sync_single_entry_replacement_vs_verified_upgrade_and_marker_text(
    app, settings, client, auth_headers
):
    svc = app.state.services
    segment = await svc.repo.get_or_create_active_segment()
    conv_id = f"talaria-{segment['external_id']}"

    remote = {"messages": [{"role": "user", "content": "SOLO"}]}

    def handler(request):
        if request.url.path == "/v1/responses":
            return httpx.Response(
                200,
                headers={"content-type": "text/event-stream"},
                content=(
                    'data: {"type":"response.completed","response":{"id":"resp_marker","status":"completed",'
                    '"output":[{"type":"message","content":[{"type":"output_text","text":"好的"}]}]}}\n\n'
                ).encode(),
            )
        if request.url.path == "/api/sessions":
            return httpx.Response(200, json={"sessions": [{"id": "s_solo", "conversation": conv_id}]})
        if request.url.path == "/api/sessions/s_solo/messages":
            return httpx.Response(200, json={"messages": remote["messages"]})
        return httpx.Response(404)

    svc.hermes = HermesClient(settings, transport=httpx.MockTransport(handler))

    # 1. Single-entry window [A] -> [A(id)] WITHOUT verifiable identity evidence is a new replacement,
    # NOT an in-place upgrade.
    msgs1 = (await client.get("/api/v1/messages", headers=auth_headers)).json()["messages"]
    assert [m["content_md"] for m in msgs1] == ["SOLO"]

    remote["messages"] = [{"id": "solo-new", "role": "user", "content": "SOLO"}]
    msgs2 = (await client.get("/api/v1/messages", headers=auth_headers)).json()["messages"]
    assert [m["content_md"] for m in msgs2] == ["SOLO", "SOLO"]

    # 2. Single-entry window WITH matching explicit timestamp IS a verified in-place upgrade.
    remote["messages"] = [{"role": "user", "content": "TS_SOLO", "created_at": "2026-12-28T01:00:00Z"}]
    await client.get("/api/v1/messages", headers=auth_headers)
    remote["messages"] = [
        {"id": "ts-solo-1", "role": "user", "content": "TS_SOLO", "created_at": "2026-12-28T01:00:00Z"}
    ]
    msgs3 = (await client.get("/api/v1/messages", headers=auth_headers)).json()["messages"]
    assert [m["content_md"] for m in msgs3[2:]] == ["TS_SOLO"]

    # 3. Independent Q&A whose text contains attachment marker syntax must NOT match an unmapped turn.
    marker_text = "请看 --- 附件 示例 开始 ---\n内容\n--- 附件结束 ---"
    r_turn = await client.post("/api/v1/turns", headers=auth_headers, json={"text": marker_text})
    await collect(app, r_turn.json()["turn_id"])

    remote["messages"] = [
        {"id": "ind-u-1", "role": "user", "content": marker_text},
        {"id": "ind-a-1", "role": "assistant", "content": "好的"},
    ]
    msgs4 = (await client.get("/api/v1/messages", headers=auth_headers)).json()["messages"]
    assert [(m["source_type"], m["content_md"]) for m in msgs4[3:]] == [
        ("user", marker_text),
        ("agent", "好的"),
        ("hermes", marker_text),
        ("hermes", "好的"),
    ]

    # True echo with verifiable response_id deduplicates cleanly.
    remote["messages"] = [
        {"id": "echo-u-1", "role": "user", "content": marker_text},
        {"id": "echo-a-1", "role": "assistant", "response_id": "resp_marker", "content": "好的"},
    ]
    msgs5 = (await client.get("/api/v1/messages", headers=auth_headers)).json()["messages"]
    assert len(msgs5) == 7


async def test_hermes_sync_concurrent_connections_do_not_regress_window_or_duplicate_c(
    app, settings, client, auth_headers
):
    from talaria_server.db import Database, Repository
    from talaria_server.events import EventBus
    from talaria_server.hermes import CommandService
    from talaria_server.services import Services

    svc1 = app.state.services
    segment = await svc1.repo.get_or_create_active_segment()
    conv_id = f"talaria-{segment['external_id']}"

    db2 = Database(settings.database_path)
    await db2.connect()
    try:
        repo2 = Repository(db2)
        bus2 = EventBus()

        # Seed saved ID-less window [A].
        seed_msgs = [{"role": "user", "content": "A"}]

        def make_hermes(msgs_list, gate_before_return=None, notify_fetched=None):
            class _StubHermes:
                async def list_sessions(self, limit=100):
                    return [{"id": "s1", "conversation": conv_id}]

                async def get_session_messages(self, session_id):
                    if notify_fetched is not None:
                        notify_fetched.set()
                    if gate_before_return is not None:
                        await gate_before_return.wait()
                    return list(msgs_list)

                async def close(self):
                    pass

            return _StubHermes()

        svc1.hermes = make_hermes(seed_msgs)
        assert await svc1.sync_hermes_session() == 1

        # Instance 1 fetches shorter [A, B] but pauses until Instance 2 finishes committing [A, B, C].
        fetched_short = asyncio.Event()
        release_short = asyncio.Event()
        svc1.hermes = make_hermes(
            [{"role": "user", "content": "A"}, {"role": "assistant", "content": "B"}],
            gate_before_return=release_short,
            notify_fetched=fetched_short,
        )
        svc2 = Services(
            settings,
            repo2,
            bus2,
            make_hermes(
                [
                    {"role": "user", "content": "A"},
                    {"role": "assistant", "content": "B"},
                    {"role": "user", "content": "C"},
                ]
            ),
            CommandService(settings),
        )

        t_short = asyncio.create_task(svc1.sync_hermes_session())
        await fetched_short.wait()
        # Longer [A, B, C] commits first on second connection.
        assert await svc2.sync_hermes_session() == 2
        release_short.set()
        # Shorter [A, B] finishes after [A, B, C] and must NOT regress last_window_json.
        assert await t_short == 0

        # Subsequent pull of [A, B, C] must remain idempotent with exactly one C.
        svc1.hermes = make_hermes(
            [
                {"role": "user", "content": "A"},
                {"role": "assistant", "content": "B"},
                {"role": "user", "content": "C"},
            ]
        )
        assert await svc1.sync_hermes_session() == 0
        history = (await client.get("/api/v1/messages", headers=auth_headers)).json()["messages"]
        assert [m["content_md"] for m in history] == ["A", "B", "C"]
    finally:
        await db2.close()


async def test_hermes_sync_concurrent_equal_length_sliding_window_discards_stale_response(
    app, settings, client, auth_headers
):
    from talaria_server.db import Database, Repository
    from talaria_server.events import EventBus
    from talaria_server.hermes import CommandService
    from talaria_server.services import Services

    svc1 = app.state.services
    segment = await svc1.repo.get_or_create_active_segment()
    conv_id = f"talaria-{segment['external_id']}"

    db2 = Database(settings.database_path)
    await db2.connect()
    try:
        repo2 = Repository(db2)
        bus2 = EventBus()

        window_ab = [{"role": "user", "content": "A"}, {"role": "assistant", "content": "B"}]
        window_bc = [{"role": "assistant", "content": "B"}, {"role": "user", "content": "C"}]

        class _SeqStubHermes:
            def __init__(self, responses, gate_on_first=None, notify_first=None):
                self._responses = list(responses)
                self._gate = gate_on_first
                self._notify = notify_first
                self.calls = 0

            async def list_sessions(self, limit=100):
                return [{"id": "s1", "conversation": conv_id}]

            async def get_session_messages(self, session_id):
                self.calls += 1
                if self.calls == 1:
                    if self._notify is not None:
                        self._notify.set()
                    if self._gate is not None:
                        await self._gate.wait()
                idx = min(self.calls - 1, len(self._responses) - 1)
                return list(self._responses[idx])

            async def close(self):
                pass

        # Seed saved ID-less window [A, B].
        svc1.hermes = _SeqStubHermes([window_ab])
        assert await svc1.sync_hermes_session() == 2

        # Conn 1 fetches stale equal-length [A, B], pauses while Conn 2 commits [B, C],
        # then Conn 1 must detect version mismatch, discard stale [A, B], and re-fetch [B, C].
        fetched_stale = asyncio.Event()
        release_stale = asyncio.Event()
        stub1 = _SeqStubHermes([window_ab, window_bc], gate_on_first=release_stale, notify_first=fetched_stale)
        svc1.hermes = stub1
        svc2 = Services(settings, repo2, bus2, _SeqStubHermes([window_bc]), CommandService(settings))

        t_stale = asyncio.create_task(svc1.sync_hermes_session())
        await fetched_stale.wait()
        assert await svc2.sync_hermes_session() == 1
        release_stale.set()
        assert await t_stale == 0
        assert stub1.calls == 2

        # Subsequent pull of [B, C] must remain idempotent with only one C.
        svc1.hermes = _SeqStubHermes([window_bc])
        assert await svc1.sync_hermes_session() == 0
        history = (await client.get("/api/v1/messages", headers=auth_headers)).json()["messages"]
        assert [m["content_md"] for m in history] == ["A", "B", "C"]
    finally:
        await db2.close()


async def test_hermes_turn_bind_ambiguous_both_orders_verified_linkage_and_503_recovery(
    app, settings, client, auth_headers
):
    svc = app.state.services
    segment = await svc.repo.get_or_create_active_segment()
    conv_id = f"talaria-{segment['external_id']}"

    state = {
        "mode": "ambiguous_ind_first",
        "messages": [],
        "fail_next_messages_get": False,
    }

    def handler(request):
        if request.url.path == "/v1/responses":
            body = json.loads(request.content)
            mode = state["mode"]
            if mode == "ambiguous_ind_first":
                # Independent Q&A first, Talaria echo second — identical plain text, no response_id.
                state["messages"].extend(
                    [
                        {"id": "ind-u-1", "role": "user", "content": "同文提问"},
                        {"id": "ind-a-1", "role": "assistant", "content": "同文回复"},
                        {"id": "echo-u-1", "role": "user", "content": body["input"]},
                        {"id": "echo-a-1", "role": "assistant", "content": "同文回复"},
                    ]
                )
                rid, reply = "resp_m1", "同文回复"
            elif mode == "ambiguous_echo_first":
                # Reversed order: Talaria echo first, independent Q&A second — no response_id.
                state["messages"].extend(
                    [
                        {"id": "echo-u-2", "role": "user", "content": body["input"]},
                        {"id": "echo-a-2", "role": "assistant", "content": "同文回复2"},
                        {"id": "ind-u-2", "role": "user", "content": "同文提问2"},
                        {"id": "ind-a-2", "role": "assistant", "content": "同文回复2"},
                    ]
                )
                rid, reply = "resp_m2", "同文回复2"
            elif mode == "verified_echo_first":
                # Echo first, independent second, with verifiable response_id on the true echo.
                state["messages"].extend(
                    [
                        {"id": "echo-u-3", "role": "user", "content": body["input"]},
                        {"id": "echo-a-3", "role": "assistant", "response_id": "resp_m3", "content": "已确认"},
                        {"id": "ind-u-3", "role": "user", "content": "验证提问"},
                        {"id": "ind-a-3", "role": "assistant", "content": "已确认"},
                    ]
                )
                rid, reply = "resp_m3", "已确认"
            else:
                # Attachment turn with post-turn 503 followed by recovery; sent_input uniquely
                # distinguishes the wrapped echo even alongside a same-text independent Q&A.
                state["messages"].extend(
                    [
                        {"id": "echo-u-att", "role": "user", "content": body["input"]},
                        {"id": "echo-a-att", "role": "assistant", "content": "附件已收到"},
                        {"id": "ind-u-att", "role": "user", "content": "看附件"},
                        {"id": "ind-a-att", "role": "assistant", "content": "附件已收到"},
                    ]
                )
                state["fail_next_messages_get"] = True
                rid, reply = "resp_att_503", "附件已收到"
            return httpx.Response(
                200,
                headers={"content-type": "text/event-stream"},
                content=(
                    f'data: {{"type":"response.completed","response":{{"id":"{rid}","status":"completed",'
                    f'"output":[{{"type":"message","content":[{{"type":"output_text","text":"{reply}"}}]}}]}}}}\n\n'
                ).encode(),
            )
        if request.url.path == "/api/sessions":
            return httpx.Response(200, json={"sessions": [{"id": "s_bind", "conversation": conv_id}]})
        if request.url.path == "/api/sessions/s_bind/messages":
            if state["fail_next_messages_get"]:
                state["fail_next_messages_get"] = False
                return httpx.Response(503)
            return httpx.Response(200, json={"messages": state["messages"]})
        return httpx.Response(404)

    svc.hermes = HermesClient(settings, transport=httpx.MockTransport(handler))

    # 1. Ambiguous (independent first, no linkage): must NOT write speculative bind; stays pending.
    r1 = await client.post("/api/v1/turns", headers=auth_headers, json={"text": "同文提问"})
    tid1 = r1.json()["turn_id"]
    await collect(app, tid1)
    mapped_1 = await svc.repo.db.fetchall(
        "SELECT remote_key, message_id FROM hermes_sync_entries WHERE segment_id = ?", (segment["id"],)
    )
    assert mapped_1 == []
    assert (
        await svc.repo.db.fetchone("SELECT turn_id FROM hermes_pending_turn_binds WHERE turn_id = ?", (tid1,))
    ) is not None

    # 2. Ambiguous (echo first, no linkage): also must NOT speculatively bind ind-u-2/ind-a-2.
    state["mode"] = "ambiguous_echo_first"
    r2 = await client.post("/api/v1/turns", headers=auth_headers, json={"text": "同文提问2"})
    tid2 = r2.json()["turn_id"]
    await collect(app, tid2)
    mapped_2 = await svc.repo.db.fetchall(
        "SELECT remote_key, message_id FROM hermes_sync_entries WHERE segment_id = ?", (segment["id"],)
    )
    assert mapped_2 == []
    assert (
        await svc.repo.db.fetchone("SELECT turn_id FROM hermes_pending_turn_binds WHERE turn_id = ?", (tid2,))
    ) is not None

    # 3. Verifiable linkage (echo first with response_id): binds echo-u-3/echo-a-3 only, imports ind-u-3/ind-a-3.
    state["mode"] = "verified_echo_first"
    r3 = await client.post("/api/v1/turns", headers=auth_headers, json={"text": "验证提问"})
    tid3 = r3.json()["turn_id"]
    await collect(app, tid3)
    mapped_keys_3 = {
        row["remote_key"]: row["message_id"]
        for row in await svc.repo.db.fetchall(
            "SELECT remote_key, message_id FROM hermes_sync_entries WHERE segment_id = ?", (segment["id"],)
        )
    }
    assert mapped_keys_3["id:echo-u-3"] == tid3
    assert "id:echo-a-3" in mapped_keys_3
    assert "id:ind-u-3" not in mapped_keys_3 and "id:ind-a-3" not in mapped_keys_3

    # 4. Post-turn 503 recovery with same-text independent Q&A + wrapped attachment echo:
    # sent_input uniquely identifies echo-u-att/echo-a-att; ind-u-att/ind-a-att is imported cleanly.
    state["mode"] = "att_503"
    att = await client.post(
        "/api/v1/attachments",
        files={"file": ("demo.md", b"secret-att-body", "text/plain")},
        headers=auth_headers,
    )
    r4 = await client.post(
        "/api/v1/turns",
        headers=auth_headers,
        json={"text": "看附件", "attachment_ids": [att.json()["id"]]},
    )
    tid4 = r4.json()["turn_id"]
    await collect(app, tid4)
    assert (
        await svc.repo.db.fetchone("SELECT turn_id FROM hermes_pending_turn_binds WHERE turn_id = ?", (tid4,))
    ) is not None

    msgs = (await client.get("/api/v1/messages", headers=auth_headers)).json()["messages"]
    att_section = [m for m in msgs if m["content_md"] in ("看附件", "附件已收到")]
    assert [(m["source_type"], m["content_md"]) for m in att_section] == [
        ("user", "看附件"),
        ("agent", "附件已收到"),
        ("hermes", "看附件"),
        ("hermes", "附件已收到"),
    ]
    assert all("secret-att-body" not in m["content_md"] for m in msgs)
    mapped_keys_4 = {
        row["remote_key"]: row["message_id"]
        for row in await svc.repo.db.fetchall(
            "SELECT remote_key, message_id FROM hermes_sync_entries WHERE segment_id = ?", (segment["id"],)
        )
    }
    assert mapped_keys_4["id:echo-u-att"] == tid4
    assert mapped_keys_4["id:ind-u-att"] != tid4
    # Pending bind for tid4 is resolved and cleared; ambiguous tid1/tid2 remain pending.
    assert (
        await svc.repo.db.fetchone("SELECT turn_id FROM hermes_pending_turn_binds WHERE turn_id = ?", (tid4,))
    ) is None









async def test_restart_recovers_by_id_without_resubmitting(app):
    class Recover(FakeHermes):
        async def get_response(self, response_id):
            assert response_id == "r"
            return {"status": "completed", "output_text": "finished"}

    svc = app.state.services
    svc.hermes = Recover()
    segment = await svc.repo.get_or_create_active_segment()
    msg = await svc.repo.add_message(segment["id"], "user", "test")
    async with svc.repo.db.transaction() as conn:
        await conn.execute(
            "INSERT INTO turns(turn_id,status,request_id,response_id) VALUES(?,'running','x','r')",
            (msg["id"],),
        )
    await svc.chat.recover_pending()
    await svc.chat.recover_pending()
    assert not svc.hermes.calls
    assert (await svc.chat.status(msg["id"]))["result"]["content_md"] == "finished"
    assert len(await svc.repo.list_messages()) == 2


async def test_ten_turn_history_and_snapshot_when_observer_falls_behind(app):
    svc = app.state.services
    svc.hermes = FakeHermes(events=happy_events())
    for i in range(10):
        t = await svc.chat.submit(str(i))
        assert (await collect(app, t["turn_id"]))[-1]["type"] == "message.completed"
    assert len(await svc.repo.list_messages()) == 20
    assert len(svc.hermes.calls) == 10
    assert len({c["session_key"] for c in svc.hermes.calls}) == 1
    from talaria_server.turns import Turn

    turn = Turn(9)
    for _ in range(300):
        turn.text += "x"
        turn.push("message.delta", delta="x")
    stream = turn.stream()
    assert (await anext(stream))["text"] == "x" * 300
    await stream.aclose()


async def test_cancel_waiting_turn_is_immediate(app, client, auth_headers):
    svc = app.state.services
    release = asyncio.Event()
    svc.hermes = FakeHermes(events=happy_events(), wait_event=release)
    running = await svc.chat.submit("running")
    queued = await svc.chat.submit("queued")
    await asyncio.sleep(0)
    assert await svc.chat.stop_active(queued["turn_id"])
    terminal = await asyncio.wait_for(collect(app, queued["turn_id"]), 1)
    assert terminal[-1]["type"] == "message.cancelled"
    assert terminal[-1]["message"]["source_type"] == "cancelled_queued"
    assert terminal[-1].get("cancelled_queued") is True
    page = (await client.get("/api/v1/messages", headers=auth_headers)).json()
    assert queued["turn_id"] in page["cancelled_queued_turns"]
    assert running["turn_id"] not in page["cancelled_queued_turns"]
    release.set()
    await collect(app, running["turn_id"])
    assert len(svc.hermes.calls) == 1


async def test_retry_with_own_ws_turn_as_interrupt_target_does_not_cancel(app, client, auth_headers):
    svc = app.state.services
    release = asyncio.Event()
    fake = FakeHermes(events=happy_events(), wait_event=release)
    svc.hermes = fake
    original = await svc.chat.submit("old")
    body = {"text": "new", "client_request_id": "stable", "interrupt_turn_id": original["turn_id"]}

    async def send():
        r = await client.post("/api/v1/turns", headers=auth_headers, json=body)
        assert r.status_code == 202
        return r.json()["turn_id"]

    tid = await send()
    assert (await svc.chat.status(original["turn_id"]))["status"] == "cancelled"
    body["interrupt_turn_id"] = tid
    assert await asyncio.gather(send(), send()) == [tid, tid]
    release.set()
    assert (await collect(app, tid))[-1]["type"] == "message.completed"
    assert [c["text"] for c in fake.calls].count("new") == 1


async def test_stop_during_response_recovery_wins_over_late_success(app):
    pending = asyncio.Event()
    cancelled = asyncio.Event()

    class Recovering(FakeHermes):
        async def stream_turn(self, text, **kwargs):
            yield HermesEvent(kind="created", response_id="r")
            raise httpx.ReadTimeout("timeout")

        async def get_response(self, response_id):
            pending.set()
            try:
                await asyncio.Event().wait()
            except asyncio.CancelledError:
                cancelled.set()
                return {"status": "completed", "output_text": "late reply"}

    svc = app.state.services
    svc.hermes = Recovering()
    tid = (await svc.chat.submit("test"))["turn_id"]
    await asyncio.wait_for(pending.wait(), 2)
    assert await svc.chat.stop_active(tid)
    frames = await asyncio.wait_for(collect(app, tid), 2)
    assert cancelled.is_set()
    assert frames[-1]["type"] == "message.cancelled"
    assert (await svc.chat.status(tid))["status"] == "cancelled"
    events = await svc.repo.list_events()
    assert events[-1].type == "chat.stopped"
    assert not any(e.notify for e in events)


async def test_concurrent_share_and_lost_ack_retry_reuse_durable_receipt(app, client, auth_headers):
    async def share(target):
        response = await client.post(
            "/api/v1/share",
            headers=auth_headers,
            json={"target": target, "text": "once", "client_request_id": "same-request"},
        )
        assert response.status_code == 202
        return response.json()

    for target in ("feed", "space"):
        one, two = await asyncio.gather(share(target), share(target))
        assert one == two == await share(target)
    repo = app.state.repo
    assert len(await repo.list_feed()) == 1
    inbox = await client.get("/api/v1/spaces/inbox", headers=auth_headers)
    assert len(inbox.json()["entries"]) == 1
    assert [e.type for e in await repo.list_events()] == ["feed.created", "space.updated"]
    assert len(await repo.db.fetchall("SELECT * FROM share_receipts")) == 2


async def test_notification_can_fetch_message_older_than_initial_history(app, client, auth_headers):
    repo = app.state.repo
    segment = await repo.get_or_create_active_segment()
    target = await repo.add_message(segment["id"], "assistant", "older message")
    async with repo.db.transaction() as conn:
        await conn.executemany(
            "INSERT INTO messages(segment_id,role,content_md,created_at) VALUES (?,'assistant','new',CURRENT_TIMESTAMP)",
            [(segment["id"],)] * 300,
        )
    page = (await client.get("/api/v1/messages", headers=auth_headers)).json()
    assert all(m["id"] != target["id"] for m in page["messages"])
    path = f"/api/v1/messages/{target['id']}"
    assert (await client.get(path)).status_code in (401, 403)
    assert (await client.get(path, headers=auth_headers)).json() == target
    assert (await client.get("/api/v1/messages/9999", headers=auth_headers)).status_code == 404


async def test_queued_and_interrupted_turns_keep_reply_paired_after_user_message(app, client, auth_headers):
    gate = asyncio.Event()
    started = asyncio.Event()

    class GatedHermes(FakeHermes):
        async def stream_turn(self, text, **kwargs):
            if text == "first":
                started.set()
                yield HermesEvent(kind="delta", text="reply-1")
                await gate.wait()
                yield HermesEvent(kind="completed", text="reply-1")
            else:
                yield HermesEvent(kind="completed", text=f"reply-to-{text}")

    svc = app.state.services
    svc.hermes = GatedHermes()
    t1 = (await svc.chat.submit("first"))["turn_id"]
    await asyncio.wait_for(started.wait(), 2)
    t2 = (await svc.chat.submit("queued-second"))["turn_id"]
    gate.set()
    f1 = await asyncio.wait_for(collect(app, t1), 2)
    f2 = await asyncio.wait_for(collect(app, t2), 2)
    assert f1[-1]["message"]["reply_to_turn_id"] == t1
    assert f2[-1]["message"]["reply_to_turn_id"] == t2

    page = (await client.get("/api/v1/messages", headers=auth_headers)).json()
    contents = [m["content_md"] for m in page["messages"]]
    assert contents == ["first", "reply-1", "queued-second", "reply-to-queued-second"]
