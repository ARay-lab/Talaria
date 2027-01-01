import json
from pathlib import Path

import httpx
import pytest
from httpx import ASGITransport

from talaria_server.config import Settings
from talaria_server.main import create_app


@pytest.fixture
def settings(tmp_path: Path) -> Settings:
    return Settings(
        talaria_token="test-token",
        database_path=tmp_path / "talaria.db",
        attachments_dir=tmp_path / "attachments",
        hermes_acp_command="talaria-test-missing-acp",
        wakeup_scheduler_enabled=False,
        feed_autonomy_scheduler_enabled=False,
        acp_warmup_enabled=False,
    )


@pytest.fixture
async def app(settings: Settings, monkeypatch):
    application = create_app(settings)
    async with application.router.lifespan_context(application):
        # Example URLs in unrelated tests must not trigger live media downloads.
        # Media tests install their own response streams or DNS-aware transport.
        application.state.services.http_transport = httpx.MockTransport(
            lambda request: httpx.Response(404)
        )
        yield application


@pytest.fixture
async def client(app):
    transport = ASGITransport(app=app)
    async with httpx.AsyncClient(transport=transport, base_url="http://test") as c:
        yield c


@pytest.fixture
def auth_headers():
    return {"Authorization": "Bearer test-token"}


def parse_sse_text(body: str) -> list[dict]:
    events = []
    event_name = None
    data_lines: list[str] = []
    for line in body.splitlines():
        if line == "":
            if data_lines:
                raw = "\n".join(data_lines)
                try:
                    data = json.loads(raw)
                except json.JSONDecodeError:
                    data = {"raw": raw}
                events.append({"event": event_name, "data": data})
            event_name = None
            data_lines = []
            continue
        if line.startswith("event:"):
            event_name = line[6:].strip()
        elif line.startswith("data:"):
            data_lines.append(line[5:].strip())
    if data_lines:
        raw = "\n".join(data_lines)
        try:
            data = json.loads(raw)
        except json.JSONDecodeError:
            data = {"raw": raw}
        events.append({"event": event_name, "data": data})
    return events


def use_fake_acp(services, fake):
    from talaria_server.runtime.acp import Session

    async def session(segment_id, **kwargs):
        return Session(str(segment_id), False)

    async def stream(sid, text, **kwargs):
        async for event in fake.stream_turn(text, session_id=sid, **kwargs):
            yield event

    runtime = services.acp_runtime
    runtime.ensure_session = session
    runtime.stream_turn = stream
    if hasattr(fake, "submit_approval"):
        runtime.submit_approval = fake.submit_approval
    return fake
