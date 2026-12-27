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
