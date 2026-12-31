import pytest
from starlette.testclient import TestClient

from talaria_server.main import create_app


def test_events_endpoint_requires_bearer_token(client):
    import anyio

    async def run():
        r = await client.get("/api/v1/events?since=0")
        assert r.status_code == 401
        r = await client.get("/api/v1/events?since=0", headers={"Authorization": "Bearer wrong"})
        assert r.status_code == 401
        r = await client.get("/api/v1/events?since=0", headers={"Authorization": "Bearer test-token"})
        assert r.status_code == 200
        assert r.json() == {"events": [], "latest_event_id": 0}

    anyio.run(run)


def test_websocket_replays_then_streams_and_answers_ping(settings):
    app = create_app(settings)
    with TestClient(app) as tc:
        seed_id = tc.portal.call(app.state.repo.append_event, "seed.one", {"a": 1})
        with tc.websocket_connect(
            "/api/v1/ws?since=0", headers={"Authorization": "Bearer test-token"}
        ) as ws:
            replay = ws.receive_json()
            assert replay["event_id"] == seed_id.event_id
            assert replay["type"] == "seed.one"

            ws.send_json({"type": "ping"})
            pong = ws.receive_json()
            assert pong == {"type": "pong"}

            async def emit():
                return await app.state.bus.emit(
                    app.state.repo, "live.two", {"b": 2}
                )

            event = tc.portal.call(emit)
            live = ws.receive_json()
            assert live["event_id"] == event.event_id
            assert live["type"] == "live.two"


def test_websocket_replay_pages_through_more_than_one_batch(settings, monkeypatch):
    from talaria_server.api import ws as ws_api

    monkeypatch.setattr(ws_api, "REPLAY_PAGE_SIZE", 2)
    app = create_app(settings)
    with TestClient(app) as tc:
        ids = []
        for i in range(5):
            ev = tc.portal.call(app.state.repo.append_event, f"bulk.{i}", {"i": i})
            ids.append(ev.event_id)
        with tc.websocket_connect(
            "/api/v1/ws?since=0", headers={"Authorization": "Bearer test-token"}
        ) as ws:
            replayed = [ws.receive_json()["event_id"] for _ in range(5)]
            assert replayed == ids

            async def emit():
                return await app.state.bus.emit(app.state.repo, "live.after", {})

            live = tc.portal.call(emit)
            assert ws.receive_json()["event_id"] == live.event_id


def test_websocket_without_snapshot_skips_existing_events(settings):
    app = create_app(settings)
    with TestClient(app) as tc:
        tc.portal.call(app.state.repo.append_event, "seed", {})
        with tc.websocket_connect(
            "/api/v1/ws?since=-1", headers={"Authorization": "Bearer test-token"}
        ) as ws:
            event = tc.portal.call(app.state.bus.emit, app.state.repo, "new", {})
            assert ws.receive_json()["event_id"] == event.event_id


def test_websocket_ignores_malformed_client_frame(settings):
    app = create_app(settings)
    with TestClient(app) as tc:
        with tc.websocket_connect(
            "/api/v1/ws?since=0", headers={"Authorization": "Bearer test-token"}
        ) as ws:
            ws.send_text("not-json")
            ws.send_json({"type": "ping"})
            assert ws.receive_json() == {"type": "pong"}


def test_websocket_rejects_wrong_token(settings):
    app = create_app(settings)
    with TestClient(app) as tc:
        with pytest.raises(Exception):
            with tc.websocket_connect("/api/v1/ws?since=0&token=wrong") as ws:
                ws.receive_json()
