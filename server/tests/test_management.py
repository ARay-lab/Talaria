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
