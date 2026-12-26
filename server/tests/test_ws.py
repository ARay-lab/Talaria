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


def test_websocket_rejects_wrong_token(settings):
    app = create_app(settings)
    with TestClient(app) as tc:
        with pytest.raises(Exception):
            with tc.websocket_connect("/api/v1/ws?since=0&token=wrong") as ws:
                ws.receive_json()
