from conftest import use_fake_acp
import asyncio

from talaria_server.hermes import HermesEvent
from test_messages_api import FakeHermes, happy_events


def render(call):
    from talaria_server.runtime.context import context_text
    return context_text(call["text"], call["quote"], call["proactive_context"], call["goal_index"])


async def collect(app, tid):
    return [f async for f in app.state.services.chat.stream(tid)]


async def test_card_commit_opens_one_turn_even_if_double_clicked(app, client, auth_headers):
    fake = FakeHermes(events=happy_events())
    svc = app.state.services
    use_fake_acp(svc, fake)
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


async def test_proactive_messages_injected_once_into_next_turn_context(
    app, settings, client, auth_headers
):

    svc = app.state.services

    fake = FakeHermes(events=happy_events())
    use_fake_acp(svc, fake)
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

    assert len(fake.calls) == 1
    first_input = render(fake.calls[0])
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
    assert len(fake.calls) == 2
    assert "[系统主动推送，非用户发言" not in render(fake.calls[1])
    assert render(fake.calls[1]) == "谢谢，收到了"

    # Stored user messages remain unmodified original text and do not leak internal column.
    history = (await client.get("/api/v1/messages", headers=auth_headers)).json()["messages"]
    user_msgs = [m for m in history if m["role"] == "user"]
    assert [m["content_md"] for m in user_msgs] == ["这个github热点没有链接啊", "谢谢，收到了"]
    assert all("context_consumed_at" not in m for m in history)


async def test_proactive_not_consumed_on_upstream_failure_or_budget_overflow(
    app, settings, client, auth_headers
):

    svc = app.state.services

    fake = FakeHermes(events=[HermesEvent("failed")])
    use_fake_acp(svc, fake)
    # 1. Failed turn must NOT consume the proactive message.
    await svc.publish_proactive_message("PUSH_MUST_SURVIVE_FAILURE")
    r1 = await client.post("/api/v1/turns", headers=auth_headers, json={"text": "try 1"})
    await collect(app, r1.json()["turn_id"])
    assert "PUSH_MUST_SURVIVE_FAILURE" in render(fake.calls[0])

    fake.events = happy_events()
    r2 = await client.post("/api/v1/turns", headers=auth_headers, json={"text": "try 2"})
    await collect(app, r2.json()["turn_id"])
    assert "PUSH_MUST_SURVIVE_FAILURE" in render(fake.calls[1])

    # 2. Messages excluded by the 8000-char budget must remain unconsumed for the next turn.
    await svc.publish_proactive_message("A" * 4000)
    await svc.publish_proactive_message("B" * 4000)
    await svc.publish_proactive_message("LATEST_OVER_BUDGET")

    r3 = await client.post("/api/v1/turns", headers=auth_headers, json={"text": "turn 3"})
    await collect(app, r3.json()["turn_id"])
    assert "LATEST_OVER_BUDGET" not in render(fake.calls[2])

    r4 = await client.post("/api/v1/turns", headers=auth_headers, json={"text": "turn 4"})
    await collect(app, r4.json()["turn_id"])
    assert "LATEST_OVER_BUDGET" in render(fake.calls[3])


async def test_ten_turn_history_and_snapshot_when_observer_falls_behind(app):
    svc = app.state.services
    fake = use_fake_acp(svc, FakeHermes(events=happy_events()))
    for i in range(10):
        t = await svc.chat.submit(str(i))
        assert (await collect(app, t["turn_id"]))[-1]["type"] == "message.completed"
    assert len(await svc.repo.list_messages()) == 20
    assert len(fake.calls) == 10
    assert len({c["session_id"] for c in fake.calls}) == 1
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
    fake = use_fake_acp(svc, FakeHermes(events=happy_events(), wait_event=release))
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
    assert len(fake.calls) == 1


async def test_retry_with_own_ws_turn_as_interrupt_target_does_not_cancel(app, client, auth_headers):
    svc = app.state.services
    release = asyncio.Event()
    fake = FakeHermes(events=happy_events(), wait_event=release)
    use_fake_acp(svc, fake)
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


async def test_concurrent_share_and_lost_ack_retry_reuse_durable_receipt(app, client, auth_headers):
    async def share(target):
        response = await client.post(
            "/api/v1/share",
            headers=auth_headers,
            json={"target": target, "text": "once", "client_request_id": "same-request"},
        )
        assert response.status_code == 202
        return response.json()

    one, two = await asyncio.gather(share("space"), share("space"))
    assert one == two == await share("space")
    repo = app.state.repo
    assert await repo.list_feed() == []
    inbox = await client.get("/api/v1/spaces/inbox", headers=auth_headers)
    assert len(inbox.json()["entries"]) == 1
    assert [e.type for e in await repo.list_events()] == ["space.updated"]
    assert len(await repo.db.fetchall("SELECT * FROM share_receipts")) == 1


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
    use_fake_acp(svc, GatedHermes())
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
