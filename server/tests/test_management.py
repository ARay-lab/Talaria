from unittest.mock import AsyncMock
from talaria_server.api import management


async def test_offline_replay_deduplicates(app, monkeypatch):
    s = app.state.services
    async with s.repo.db.transaction() as conn:
        await conn.execute("INSERT INTO assistant_jobs VALUES ('profile','job')")
    monkeypatch.setattr(management, "instance", lambda s: "profile")
    result = {"items": [dict(job="job", id="run1", text="first"), dict(job="job", id="run2", text="second")]}
    monkeypatch.setattr(management, "invoke", AsyncMock(return_value=result))
    await management.collect(s)
    await management.prepare(s)
    await management.collect(s)
    assert len(await s.repo.db.fetchall("SELECT * FROM assistant_runs")) == 2
    assert len(await s.repo.db.fetchall("SELECT * FROM events WHERE type='chat.proactive'")) == 2
    assert len(await s.repo.db.fetchall("SELECT * FROM messages WHERE role='assistant'")) == 2


async def test_unbound_jobs(client, auth_headers):
    assert (await client.get("/api/v1/assistant/jobs", headers=auth_headers)).status_code == 409
    assert (await client.put("/api/v1/assistant/jobs", headers=auth_headers, json={
        "instance": "fake", "action": "create", "script": "bad"})).status_code == 422


async def test_skill_list_and_readonly(app, client, auth_headers, monkeypatch):
    monkeypatch.setattr(management, "instance", lambda s: "profile")
    call = AsyncMock(return_value={"items": []})
    monkeypatch.setattr(management, "invoke", call)
    app.state.settings.assistant_read_only = True
    url = "/api/v1/assistant/skills"
    assert (await client.get(url, headers=auth_headers)).json()["readonly"]
    body = dict(instance="profile", id="id", version="v", action="toggle", enabled=True)
    assert (await client.put(url, json=body, headers=auth_headers)).status_code == 403
    assert (await client.put(url, json={**body, "path": "x"}, headers=auth_headers)).status_code == 422
    call.assert_awaited_once()


async def test_connector_tool_selection(app, client, auth_headers, monkeypatch):
    monkeypatch.setattr(management, "instance", lambda s: "profile")
    call = AsyncMock(side_effect=[{"ok": True, "tools": ["ping"]}, {"include": ["ping"]}])
    monkeypatch.setattr(management, "invoke", call)
    url = "/api/v1/assistant/connectors"
    body = dict(instance="profile", id="id", version="v", action="tools", include=["ping"])
    assert (await client.put(url, json=body, headers=auth_headers)).status_code == 409
    assert (await client.put(url, json={**body, "action":"test"}, headers=auth_headers)).status_code == 200
    assert (await client.put(url, json={**body, "include":["unknown"]}, headers=auth_headers)).status_code == 409
    assert (await client.put(url, json=body, headers=auth_headers)).status_code == 200
    assert (await client.put(url, json={**body, "command":"x"}, headers=auth_headers)).status_code == 422
    assert call.await_count == 2


def test_job_metadata_does_not_invalidate_configuration():
    from talaria_server.runtime.local_modules import job_view
    job = dict(id="demo", name="task", deliver="local")
    listed = job_view(dict(job, latest_execution={"id": "previous"}, live_execution={"id": "live"}))
    assert listed["running"]
    assert listed["version"] == job_view(job)["version"]
    assert listed["version"] != job_view(dict(job, name="changed"))["version"]
    assert not job_view(dict(job, script="example"))["editable"]


async def test_restart_between_subscription_and_delivery(settings, monkeypatch):
    from talaria_server.main import create_app

    monkeypatch.setattr(management, "instance", lambda s: "profile")
    result = dict(items=[dict(job="job", id="2027-01-01_10-00-00", text="offline result")])
    monkeypatch.setattr(management, "invoke", AsyncMock(return_value=result))
    for phase in ("subscribe", "recover", "replay"):
        application = create_app(settings)
        async with application.router.lifespan_context(application):
            s = application.state.services
            if phase == "subscribe":
                async with s.repo.db.transaction() as conn:
                    await conn.execute("INSERT INTO assistant_jobs VALUES ('profile','job')")
                continue
            await management.collect(s)
            messages = await s.repo.db.fetchall("SELECT content_md FROM messages WHERE role='assistant'")
            assert [r[0] for r in messages] == ["offline result"]
            events = await s.repo.db.fetchall("SELECT payload_json FROM events WHERE type='chat.proactive'")
            assert len(events) == 1 and "offline result" in events[0][0]
