from __future__ import annotations

import pytest
from starlette.testclient import TestClient

from talaria_server.config import Settings
from talaria_server.main import create_app

PNG_BYTES = b"\x89PNG\r\n\x1a\n" + b"fake-avatar-bytes"


class HealthHermes:
    def __init__(self) -> None:
        self.result: dict = {"status": "ok", "reachable": True}
        self.calls = 0

    async def health(self) -> dict:
        self.calls += 1
        return dict(self.result)

    async def close(self) -> None:
        pass


@pytest.mark.asyncio
async def test_profile_patch_allows_clearing_avatar_and_resetting_name_and_emits_event(
    app, client, auth_headers
):
    r = await client.patch(
        "/api/v1/profile",
        headers=auth_headers,
        json={"assistant": {"name": "飞鞋", "avatar_url": "/api/v1/attachments/abc"}},
    )
    assert r.status_code == 200
    data = r.json()
    assert data["assistant"] == {
        "name": "飞鞋",
        "avatar_url": "/api/v1/attachments/abc",
    }

    stored = await app.state.repo.get_profile()
    assert stored["assistant"] == data["assistant"]
    events = await app.state.repo.list_events(0)
    assert events[-1].type == "profile.updated"
    assert events[-1].payload["assistant"]["name"] == "飞鞋"

    # Explicit null / blank values restore defaults instead of being ignored.
    cleared = await client.patch(
        "/api/v1/profile",
        headers=auth_headers,
        json={"assistant": {"name": "  ", "avatar_url": None}},
    )
    assert cleared.status_code == 200
    reset = cleared.json()["assistant"]
    assert reset["name"] == "Hermes"
    assert reset["avatar_url"] is None
    assert cleared.json()["theme"]["mode"] in {"system", "light", "dark"}


@pytest.mark.asyncio
async def test_profile_avatar_upload_persists_attachment_and_is_served_with_auth(
    app, client, auth_headers
):
    unauth = await client.post(
        "/api/v1/profile/avatar",
        files={"file": ("avatar.png", PNG_BYTES, "image/png")},
    )
    assert unauth.status_code == 401

    directory = app.state.settings.attachments_dir
    before_files = set(directory.glob("*"))
    count_sql = "SELECT COUNT(*) AS n FROM attachments"
    before_count = (await app.state.db.fetchone(count_sql))["n"]
    for filename, mime in [("notes.txt", "text/plain"), ("fake.png", "image/png")]:
        rejected = await client.post(
            "/api/v1/profile/avatar",
            headers=auth_headers,
            files={"file": (filename, b"not an image", mime)},
        )
        assert rejected.status_code == 422
        assert set(directory.glob("*")) == before_files
        assert (await app.state.db.fetchone(count_sql))["n"] == before_count

    uploaded = await client.post(
        "/api/v1/profile/avatar",
        headers=auth_headers,
        files={"file": ("avatar.png", PNG_BYTES, "image/png")},
    )
    assert uploaded.status_code == 200, uploaded.text
    body = uploaded.json()
    avatar_url = body["url"]
    assert avatar_url.startswith("/api/v1/attachments/")
    assert body["kind"] == "image"
    # Upload only hosts the file; saving the profile is an explicit PATCH.
    assert (await client.get("/api/v1/profile", headers=auth_headers)).json()[
        "assistant"
    ]["avatar_url"] is None

    saved = await client.patch(
        "/api/v1/profile",
        headers=auth_headers,
        json={"assistant": {"avatar_url": avatar_url}},
    )
    assert saved.status_code == 200
    assert saved.json()["assistant"]["avatar_url"] == avatar_url
    events = await app.state.repo.list_events(0)
    assert events[-1].type == "profile.updated"
    assert events[-1].payload["assistant"]["avatar_url"] == avatar_url

    assert (await client.get(avatar_url)).status_code == 401
    download = await client.get(avatar_url, headers=auth_headers)
    assert download.status_code == 200
    assert download.content == PNG_BYTES
    assert download.headers["content-type"].startswith("image/png")

    # Restarting the server against the same data directory keeps the avatar.
    settings = app.state.settings
    restarted = create_app(settings)
    async with restarted.router.lifespan_context(restarted):
        async with __import__("httpx").AsyncClient(
            transport=__import__("httpx").ASGITransport(app=restarted),
            base_url="http://test",
        ) as c:
            profile = (await c.get("/api/v1/profile", headers=auth_headers)).json()
            assert profile["assistant"]["avatar_url"] == avatar_url
            again = await c.get(avatar_url, headers=auth_headers)
            assert again.status_code == 200
            assert again.content == PNG_BYTES


@pytest.mark.asyncio
async def test_profile_and_health_probe_broadcast_only_on_status_change(
    app, client, auth_headers
):
    fake = HealthHermes()
    app.state.services.hermes = fake

    r = await client.get("/api/v1/profile", headers=auth_headers)
    assert r.status_code == 200
    health = r.json()["server"]["health"]
    assert health == {"status": "ok", "reachable": True}

    before = [
        e for e in await app.state.repo.list_events(0) if e.type == "server.health"
    ]
    # First observation establishes the baseline silently unless it changed.
    fake.result = {"status": "unreachable", "reachable": False, "error": "connection refused"}
    r = await client.get("/api/v1/profile", headers=auth_headers)
    health = r.json()["server"]["health"]
    assert health["reachable"] is False
    assert health["status"] == "unreachable"
    events = await app.state.repo.list_events(0)
    health_events = [e for e in events if e.type == "server.health"]
    assert len(health_events) == len(before) + 1
    latest = health_events[-1].payload
    assert latest["hermes_reachable"] is False
    assert latest["hermes_status"] == "unreachable"
    assert "connection refused" in latest.get("error", "")

    # Repeating the same health state does not append another broadcast.
    await app.state.services.probe_hermes_health()
    await app.state.services.probe_hermes_health()
    repeated = [
        e for e in await app.state.repo.list_events(0) if e.type == "server.health"
    ]
    assert len(repeated) == len(health_events)

    # Recovery broadcasts another change.
    fake.result = {"status": "ok", "reachable": True}
    await app.state.services.probe_hermes_health()
    recovered = [
        e for e in await app.state.repo.list_events(0) if e.type == "server.health"
    ]
    assert len(recovered) == len(repeated) + 1
    assert recovered[-1].payload["hermes_reachable"] is True
    assert recovered[-1].payload["hermes_status"] == "ok"


def test_websocket_health_handshake_reports_latest_health(settings: Settings):
    app = create_app(settings)
    with TestClient(app) as tc:
        fake = HealthHermes()
        app.state.services.hermes = fake
        with tc.websocket_connect(
            "/api/v1/ws?since=0&health=1",
            headers={"Authorization": "Bearer test-token"},
        ) as ws:
            frame = ws.receive_json()
            assert frame["type"] == "server.health"
            assert frame["payload"]["hermes_reachable"] is True
            assert frame["payload"]["hermes_status"] == "ok"
            assert "event_id" not in frame

        fake.result = {"status": "unreachable", "reachable": False}
        with tc.websocket_connect(
            "/api/v1/ws?since=0&health=1",
            headers={"Authorization": "Bearer test-token"},
        ) as ws:
            frame = ws.receive_json()
            assert frame["type"] == "server.health"
            assert frame["payload"]["hermes_reachable"] is False
            assert frame["payload"]["hermes_status"] == "unreachable"
