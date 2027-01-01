import http.client
import socket
import sys
from contextlib import contextmanager
from copy import deepcopy
from types import SimpleNamespace

import pytest

from talaria_server.runtime import local_modules as module


async def test_validation_never_echoes_credentials(client, auth_headers):
    response = await client.put("/api/v1/assistant/connectors", headers=auth_headers,
                                json=dict(action="create", bearer="private-value", command="no"))
    assert response.status_code == 422
    assert "private-value" not in response.text


@pytest.mark.parametrize("url", ["https://user:pass@service.test", "file:///etc", "http://127.0.0.1",
                                 "https://service.test/?secret=a", "https://service.test#fragment"])
def test_invalid_target(url):
    with pytest.raises(ValueError):
        module.http_target(url)


def test_rejects_mixed_dns_and_redirect(monkeypatch):
    answers = [(0, 0, 0, "", ("1.1.1.1", 443)), (0, 0, 0, "", ("10.0.0.8", 443))]
    monkeypatch.setattr(socket, "getaddrinfo", lambda *a, **kw: answers)
    with pytest.raises(ValueError):
        module.http_target("https://service.test")
    answers.pop()
    monkeypatch.setattr(http.client.HTTPSConnection, "request", lambda *a: None)
    monkeypatch.setattr(http.client.HTTPSConnection, "getresponse", lambda self: SimpleNamespace(status=307))
    with pytest.raises(ValueError):
        module.probe_http({"url": "https://service.test"})


def test_config_transactions(monkeypatch):
    local = dict(command="local", args=["hidden"], tools={"include": ["ping"]})
    raw = dict(mcp_servers={"local": local}, other="keep")
    locked = False

    @contextmanager
    def edit(path):
        nonlocal locked
        locked = True
        try:
            yield deepcopy(raw)
        finally:
            locked = False

    def write(path, updated):
        assert locked
        raw.update(updated)

    env = {}
    monkeypatch.setattr(module, "profile_values", lambda config: env)
    config = SimpleNamespace(save_env_value=env.__setitem__, get_config_path=lambda: None, user_config_edit=edit, _write_user_config=write,
                             require_readable_config_before_write=lambda path: raw)
    monkeypatch.setitem(sys.modules, "hermes_cli", SimpleNamespace(config=config))
    monkeypatch.setitem(sys.modules, "tui_gateway.mcp_rpc_helpers", SimpleNamespace(
        server_configs_with_sources=lambda rows: ({**rows, "plugin": {}},
                                                  {**dict.fromkeys(rows), "plugin": "owner"})))
    probes = []
    monkeypatch.setattr(module, "probe_http", lambda cfg: probes.append(deepcopy(cfg)) or True)

    def call(action, **kw):
        return module.connectors(dict(action=action, **kw))

    def key(name):
        rows = call("list")["items"]
        assert "private-value" not in str(rows) and "hidden" not in str(rows)
        item = next(r for r in rows if r["name"] == name)
        return {k: item[k] for k in ("id", "version")}

    for name in ("plugin", "local"):
        with pytest.raises(ValueError):
            call("update", **key(name), url="https://service.test")
    with pytest.raises(ValueError):
        call("delete", **key("plugin"))
    draft = dict(name="demo", url="https://service.test/mcp", bearer="private-value", headers={"X-Key": "key"})
    call("test", **draft)
    assert "demo" not in raw["mcp_servers"]
    with monkeypatch.context() as failed:
        failed.setattr(module, "probe_http", lambda cfg: False)
        with pytest.raises(ValueError):
            call("create", **draft)
        assert "demo" not in raw["mcp_servers"]
    call("create", **draft)
    with monkeypatch.context() as failed:
        failed.setattr(module, "probe_http", lambda cfg: False)
        with pytest.raises(ValueError):
            call("toggle", **key("demo"), enabled=True)
        assert not raw["mcp_servers"]["demo"]["enabled"]
        raw["mcp_servers"]["demo"]["enabled"] = True
        with pytest.raises(ValueError):
            call("update", **key("demo"), timeout=99)
        assert "timeout" not in raw["mcp_servers"]["demo"]
    demo = raw["mcp_servers"]["demo"]
    assert "private-value" not in str(raw)
    assert list(env.values()) == ["private-value"]
    with monkeypatch.context() as failed:
        failed.setattr(config, "save_env_value", lambda *args: None)
        with pytest.raises(ValueError):
            call("update", **key("demo"), bearer="rotated")
    assert list(env.values()) == ["private-value"]
    call("update", **key("demo"), bearer="rotated")
    assert list(env.values()) == ["private-value", "rotated"]
    before = deepcopy(raw)
    with monkeypatch.context() as failed:
        def fail_write(*args):
            raise OSError("write failed")
        failed.setattr(config, "_write_user_config", fail_write)
        with pytest.raises(OSError):
            call("update", **key("demo"), bearer="replacement")
    assert raw == before
    assert module.probe_config(raw["mcp_servers"]["demo"], config)["headers"]["Authorization"] == "Bearer rotated"
    demo = raw["mcp_servers"]["demo"]
    demo["tools"] = local["tools"]
    old = key("demo")
    call("test", **old, url="https://new.test")
    assert "headers" not in probes[-1] and "headers" in demo
    call("update", **old, url="https://new.test", timeout=10)
    assert "headers" not in raw["mcp_servers"]["demo"]
    assert raw["mcp_servers"]["demo"]["tools"] == local["tools"]
    with pytest.raises(ValueError):
        call("toggle", **old, enabled=True)
    call("delete", **key("demo"))
    assert raw == dict(mcp_servers={"local": local}, other="keep")


def test_native_reference_is_bound_to_existing_profile(monkeypatch):
    original = dict(url="https://example.org/mcp", headers={"Authorization": "Bearer ${MCP_GITHUB_API_KEY}"})
    monkeypatch.setattr(module, "profile_values", lambda config: {"MCP_GITHUB_API_KEY": "local"})
    candidate = module.http_candidate(original, {"timeout": 5})
    assert module.probe_config(candidate, None)["headers"]["Authorization"] == "Bearer local"
    assert candidate["headers"] == original["headers"]
    assert "headers" not in module.http_candidate(original, {"url": "https://example.net/mcp"})
    with pytest.raises(ValueError):
        module.http_candidate(original, {"bearer": "${MCP_OTHER}"})
    monkeypatch.setenv("MCP_GITHUB_API_KEY", "ambient")
    monkeypatch.setattr(module, "profile_values", lambda config: {})
    with pytest.raises(ValueError):
        module.probe_config(candidate, None)


def test_safe_endpoint_display():
    assert module.display_address("https://example.org:8443/api/v1/mcp") == "https://example.org:8443/api/v1/mcp"
    assert "sk-private" not in module.display_address("https://example.org/sk-private")
    url = "https://user:pass@example.org/token/private?key=secret#hidden"
    assert module.display_address(url) == "https://example.org/token/…?…"


def test_header_patch_preserves_other_values():
    original = dict(url="https://example.org", headers={"X-One": "first", "X-Two": "second", "X-Three": "third"})
    updated = module.http_candidate(original, dict(headers={"X-ONE": "new"}, remove_headers=["x-two"]))
    assert updated["headers"] == {"X-ONE": "new", "X-Three": "third"}
    assert "third" not in str(module.connector_view("demo", updated, None))
    assert original["headers"]["X-One"] == "first"
