import asyncio
import json
import shlex
import sys

import httpx
import pytest

from talaria_server.config import Settings
from talaria_server.runtime.acp import ACPError
from talaria_server.turns import Conflict

STUB = r"""
import json, os, sys, urllib.request
from pathlib import Path

def send(**data):
    print(json.dumps(dict(jsonrpc="2.0", **data)), flush=True)

assert not {"TALARIA_TOKEN", "TALARIA_MCP_TOKEN"} & os.environ.keys()
for line in sys.stdin:
    frame = json.loads(line)
    if "method" not in frame:
        assert frame["result"] == {"ack": True}
        continue
    key, method, params = frame["id"], frame["method"], frame["params"]
    assert frame["jsonrpc"] == "2.0"
    result = {}
    if method == "initialize":
        assert params["protocolVersion"] == 1 and params["clientInfo"]["name"] == "talaria"
        result = dict(protocolVersion=1, agentCapabilities=dict(loadSession=True))
    elif method in ("session/new", "session/load"):
        assert params["cwd"] == os.getcwd()
        server, = params["mcpServers"]
        assert server["name"] == "talaria" and server["type"] == "http"
        headers = {item["name"]: item["value"] for item in server["headers"]}
        assert headers["Authorization"] == "Bearer restricted-secret"
        if Path("error").exists():
            send(id=key, error=dict(code=-32000, message=Path("error").read_text(), data=server))
            continue
        if Path("online").exists():
            req = urllib.request.Request(server["url"], b"{}", headers)
            urllib.request.build_opener(urllib.request.ProxyHandler({})).open(req, timeout=3).read()
        if method == "session/new":
            assert not Path("created").exists()
            Path("created").touch()
            result = {"sessionId":"saved"}
        else:
            assert params["sessionId"] == "saved"
            send(method="session/update", params=dict(sessionId="saved"))
            send(id="server", method="session/request_permission", params=dict(sessionId="saved"))
            assert json.loads(next(sys.stdin))["result"] == {"ack":True}
    elif method == "session/close":
        assert params["sessionId"] == "saved"
        Path("closed").touch()
    elif method == "exit":
        sys.exit(1)
    elif method == "wait":
        continue
    elif method == "first":
        first = key
        continue
    elif method == "second":
        send(id=key, result=2)
        send(id=first, result=1)
        continue
    else:
        raise AssertionError(method)
    send(id=key, result=result)
"""


@pytest.fixture
async def foundation(settings, tmp_path, monkeypatch):
    from talaria_server.main import create_app
    from talaria_server.hermes import HermesClient

    script = tmp_path / "fake acp.py"
    script.write_text(STUB)
    settings.hermes_acp_command = shlex.join([sys.executable, str(script)])
    settings.hermes_transport = "acp"
    settings.acp_cwd = tmp_path
    settings.mcp_token = "restricted-secret"
    monkeypatch.setenv("TALARIA_TOKEN", settings.talaria_token)
    monkeypatch.setenv("TALARIA_MCP_TOKEN", settings.mcp_token)
    monkeypatch.setattr("talaria_server.main.HermesClient", lambda cfg: HermesClient(
        cfg, transport=httpx.MockTransport(lambda _: httpx.Response(404))))
    app = create_app(settings)
    async with app.router.lifespan_context(app):
        async with httpx.AsyncClient(transport=httpx.ASGITransport(app=app),
                                     base_url="http://127.0.0.1:8765") as client:
            # Forward the subprocess's authenticated discovery to the real ASGI route.
            async def forward(reader, writer):
                try:
                    head = await reader.readuntil(b"\r\n\r\n")
                    headers = dict(line.split(": ", 1) for line in head.decode().splitlines()[1:] if line)
                    headers.pop("Content-Type", None)
                    headers.pop("Content-Length", None)
                    headers["Accept"] = "application/json, text/event-stream"
                    result = await client.post("/mcp", headers=headers, json={
                        "jsonrpc": "2.0", "id": 1, "method": "tools/list", "params": {}})
                    assert result.json()["result"]["tools"]
                    writer.write(b"HTTP/1.0 200 OK\r\n\r\n")
                    await writer.drain()
                finally:
                    writer.close()
                    await writer.wait_closed()

            async with await asyncio.start_server(forward, "127.0.0.1", 0) as server:
                settings.mcp_internal_url = f"http://127.0.0.1:{server.sockets[0].getsockname()[1]}/mcp"
                yield app.state.services, client


async def test_mount_rebind_replay_and_auth(foundation, auth_headers, tmp_path, caplog):
    services, client = foundation
    backend = services.acp_runtime
    sid = (await services.execute_command("/new"))["segment_id"]
    assert backend.rpc is None
    assert (await client.post("/mcp", headers=auth_headers)).status_code == 401
    restricted = {"Authorization": "Bearer restricted-secret"}
    assert (await client.get("/api/v1/profile", headers=restricted)).status_code == 401
    await client.post("/mcp", headers=restricted, json={})
    response = await client.post("/api/v1/acp/probe", headers=auth_headers)
    assert response.json()["mcp_degraded"] and response.json()["reason"]
    assert (await services.repo.segment_binding(sid))["upstream_session_id"] == "saved"
    assert backend.agent_capabilities["loadSession"]
    events = []

    async def record(params, replay):
        events.append((params["sessionId"], replay))
        return {"ack": True}

    backend.handlers.update({"session/update": record, "session/request_permission": record})
    (tmp_path / "online").touch()
    session = await backend.ensure_session(sid)
    assert (tmp_path / "closed").exists()
    assert not session.mcp_degraded
    assert events == [("saved", True)] * 2
    assert not backend.rpc.replaying
    await backend.close()
    assert (await backend.ensure_session(sid)).session_id == "saved"
    assert len(events) == 4
    profile = await client.get("/api/v1/profile", headers=auth_headers)
    data = profile.json()["server"]["diagnostics"]
    assert data["acp"]["running"] and data["acp"]["mcp_degraded"] is False
    assert data["mcp"]["request_count"] == 3
    for secret in ("test-token", "restricted-secret", "Bearer restricted-secret"):
        assert secret not in profile.text + caplog.text + response.text


@pytest.mark.parametrize("code", ["acp_mcp_policy_conflict", "acp_mcp_policy_unavailable",
                                  "acp_policy_unavailable"])
async def test_policy_errors_are_sanitized(foundation, tmp_path, code, caplog):
    services, client = foundation
    (tmp_path / "error").write_text(code + " test-token")
    sid = (await services.execute_command("/new"))["segment_id"]
    backend = services.acp_runtime
    with pytest.raises(ACPError, match=code) as exc:
        await backend.ensure_session(sid)
    output = str(exc.value) + json.dumps(await backend.health()) + caplog.text
    for secret in ("test-token", "restricted-secret", "Authorization"):
        assert secret not in output


async def test_rpc_multiplex_timeout_and_restart(foundation, tmp_path):
    services, _ = foundation
    sid = (await services.execute_command("/new"))["segment_id"]
    backend = services.acp_runtime
    await backend.ensure_session(sid)
    rpc = backend.rpc
    assert await asyncio.gather(rpc.request("first", {}), rpc.request("second", {})) == [1, 2]
    with pytest.raises(ACPError, match="timed out"):
        await rpc.request("wait", {}, timeout=0.02)
    with pytest.raises(ACPError, match="lost"):
        await rpc.request("exit", {})
    assert not rpc.pending and not (await backend.diagnostics())["running"]

    async def ack(params, replay):
        return {"ack": True}

    backend.handlers["session/request_permission"] = ack
    assert (await backend.ensure_session(sid)).session_id == "saved"
    assert backend.rpc is not rpc


async def test_pinning_and_fail_closed(foundation):
    services, _ = foundation
    old = await services.repo.get_or_create_active_segment()
    assert await services.chat.session_key(old) == "talaria-test"
    with pytest.raises(ACPError):
        await services.acp_runtime.ensure_session(old["id"])
    sid = (await services.execute_command("/new"))["segment_id"]
    with pytest.raises(Conflict, match="MCP"):
        await services.chat.submit("hello")
    services.settings.hermes_transport = "http"
    with pytest.raises(Conflict, match="不可用"):
        await services.chat.submit("hello")
    assert (await services.repo.segment_binding(sid))["runtime_backend"] == "acp"
    new = (await services.execute_command("/new"))["segment_id"]
    services.settings.hermes_transport = "acp"
    assert (await services.repo.segment_binding(new))["runtime_backend"] == "http"
    assert await services.chat.session_key({"id": new}) != "talaria-test"


def test_config(monkeypatch):
    monkeypatch.setenv("TALARIA_PORT", "8888")
    monkeypatch.delenv("TALARIA_MCP_INTERNAL_URL", raising=False)
    assert Settings.from_env().mcp_internal_url == "http://127.0.0.1:8888/mcp"
    assert Settings().hermes_transport == "http"
    with pytest.raises(ValueError):
        Settings(hermes_transport="typo")


async def test_auto_selects_only_at_new_and_close_clears_mount(foundation):
    services, _ = foundation
    services.settings.hermes_transport = "auto"
    sid = (await services.execute_command("/new"))["segment_id"]
    assert (await services.repo.segment_binding(sid))["runtime_backend"] == "acp"
    await services.probe_acp()
    assert (await services.acp_runtime.health())["status"] == "degraded"
    diagnostics = await services.hermes_diagnostics()
    assert diagnostics["transport"] == "acp"
    assert diagnostics["capabilities"]["dynamic_mcp"]
    assert not diagnostics["capabilities"]["reliable_recovery"]
    services.acp_runtime.argv = []
    await services.execute_command("/new")
    assert await services.repo.active_backend() == "http"
    assert (await services.acp_runtime.diagnostics())["mcp_degraded"] is None
    assert (await services.repo.segment_binding(sid))["upstream_session_id"] == "saved"


async def test_unconfirmed_acp_turn_never_recovers_over_http(foundation, monkeypatch):
    services, _ = foundation
    sid = (await services.execute_command("/new"))["segment_id"]
    message = await services.repo.add_message(sid, "user", "pending")
    async with services.repo.db.transaction() as conn:
        await conn.execute(
            "INSERT INTO turns(turn_id, request_id, status, response_id) VALUES(?,?,?,?)",
            (message["id"], "pending", "running", "run_must_not_be_touched"),
        )
    services.settings.hermes_transport = "http"

    async def forbidden(*args, **kwargs):
        pytest.fail("HTTP recovery crossed the segment boundary")

    monkeypatch.setattr(services.hermes, "get_response", forbidden)
    monkeypatch.setattr(services.hermes, "stop_run", forbidden)
    await services.chat.recover_pending()
    status = await services.chat.status(message["id"])
    assert status["result_id"] and status["outcome"] == "outcome_unknown"
    assert "未确认" in status["result"]["content_md"]
