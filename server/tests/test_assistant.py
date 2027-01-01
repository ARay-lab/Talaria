from types import SimpleNamespace
from unittest.mock import AsyncMock

import pytest

from talaria_server.runtime.acp import Session

ROOT = "/api/v1/assistant"


def options(model="openrouter:a", effort="low"):
    return dict(configOptions=[
        dict(id="model", currentValue=model, options=[dict(value=v) for v in ("openrouter:a", "b")]),
        dict(id="reasoning_effort", currentValue=effort, options=[dict(value="high")]),
        dict(id="mode", currentValue="ask", options=[dict(value="allow")]),
    ])


@pytest.fixture
async def runtime(app, monkeypatch):
    s = app.state.services
    rt = s.acp_runtime
    segment = await s.repo.get_or_create_active_segment()
    await s.repo.bind_acp_session(segment["id"], "one")
    rt._sessions[segment["id"]] = Session("one", False, "probe", "generation")
    monkeypatch.setattr(rt, "rpc", SimpleNamespace(running=True, request=AsyncMock()))
    monkeypatch.setattr(rt, "_initialized", True)
    rt.remember_options("one", options())
    yield rt
    rt.rpc = None


async def test_no_session(client, auth_headers):
    assert (await client.get(ROOT + "/models")).status_code == 401
    data = (await client.get(ROOT + "/capabilities", headers=auth_headers)).json()
    assert not data["session"]
    assert all(not action["writable"] for action in data["actions"].values())


async def test_switch(runtime, client, auth_headers, app):
    url = ROOT + "/models/session"
    data = (await client.get(ROOT + "/models", headers=auth_headers)).json()
    assert not data["actions"]["default"]["writable"]
    assert "mode" not in data["actions"]
    change = dict(session="one", version="generation", key="model", previous="openrouter:a", value="b")
    for invalid in [dict(session="old"), dict(version="old"), dict(value="unknown"), dict(key="mode")]:
        assert (await client.put(url, headers=auth_headers, json=change | invalid)).status_code in (409, 422)
    runtime.streams["one"] = True
    assert (await client.put(url, headers=auth_headers, json=change)).status_code == 409
    runtime.streams.clear()
    runtime.rpc.request.assert_not_called()
    runtime.rpc.request.return_value = options("openrouter:b")
    assert (await client.put(url, headers=auth_headers, json=change)).json() == {"current": "openrouter:b"}
    runtime.rpc.request.assert_awaited_once_with("session/set_config_option", dict(
        sessionId="one", configId="model", value="b"), timeout=12)
    assert await app.state.services.session_model() == "openrouter:b"
    change.update(key="reasoning_effort", previous="low", value="high")
    assert (await client.put(url, headers=auth_headers, json=change)).status_code == 409
    runtime.rpc.request.return_value = options("openrouter:b", "high")
    assert (await client.put(url, headers=auth_headers, json=change)).json()["current"] == "high"


async def test_default_scope_and_policy(runtime, app, client, auth_headers, monkeypatch):
    from talaria_server.api import assistant
    monkeypatch.setattr(assistant, "binding", lambda rt: True)
    save = AsyncMock(return_value="openrouter:a")
    monkeypatch.setattr(assistant, "default_model", save)
    change = dict(session="one", version="generation", key="model", previous="openrouter:z", value="openrouter:a")
    runtime.remember_options("one", options("openrouter:b"))
    assert (await client.put(ROOT + "/models/default", headers=auth_headers, json=change)).status_code == 200
    assert runtime.models["one"] == "openrouter:b"
    runtime.rpc.request.assert_not_called()
    app.state.settings.assistant_read_only = True
    for scope in ("session", "default"):
        assert (await client.put(ROOT + "/models/" + scope, headers=auth_headers, json=change)).status_code == 403
    save.assert_awaited_once()


async def test_runtime_credential_cannot_manage(client, settings):
    token = settings.runtime_token
    assert token != settings.talaria_token
    assert (await client.get(ROOT + "/models", headers={"Authorization": "Bearer " + token})).status_code == 401


def test_profile_binding(tmp_path):
    import subprocess
    import sys
    from talaria_server.runtime.default_model import binding, _LAUNCHER

    if not sys.platform.startswith("linux"):
        pytest.skip("Linux process binding")
    launcher = tmp_path / "hermes-acp"
    launcher.write_text("#!" + sys.executable + "\n" + _LAUNCHER)
    launcher.chmod(0o700)
    package = tmp_path / "acp_adapter"
    package.mkdir()
    (package / "__init__.py").touch()
    (package / "entry.py").write_text("def main():\n print('ready', flush=True)\n input()\n")
    for profile in ("a", "b"):
        home = tmp_path / profile
        home.mkdir()
        (home / "config.yaml").touch()
        env = dict(HOME=str(tmp_path), HERMES_HOME=str(home), PRIVATE="excluded")
        with subprocess.Popen([launcher], stdin=subprocess.PIPE, stdout=subprocess.PIPE, env=env) as proc:
            assert proc.stdout.readline() == b"ready\n"
            runtime = SimpleNamespace(argv=[str(launcher)], rpc=SimpleNamespace(process=proc, running=True))
            python, clean = binding(runtime)
            assert python == sys.executable and clean["HERMES_HOME"] == str(home)
            assert "PRIVATE" not in clean
            runtime.argv = ["ssh", "remote", "hermes-acp"]
            assert binding(runtime) is None
            runtime.argv = [str(launcher)]
            launcher.write_text("#!/bin/sh\nexit 1\n")
            assert binding(runtime) is None
            launcher.write_text("#!" + sys.executable + "\n" + _LAUNCHER)
            proc.communicate(b"\n")


async def test_reconnect_during_probe(runtime, client, auth_headers, monkeypatch):
    from talaria_server.api import assistant

    async def reconnect(rt):
        segment = next(iter(rt._sessions))
        rt._sessions[segment] = Session("one", False)
        return "openrouter:old"

    monkeypatch.setattr(assistant, "binding", lambda rt: True)
    monkeypatch.setattr(assistant, "default_model", reconnect)
    response = await client.get(ROOT + "/models", headers=auth_headers)
    assert response.status_code == 409
    assert "openrouter:old" not in response.text


async def test_writes_never_queue(runtime, app, client, auth_headers):
    services = app.state.services
    change = dict(session="one", version="generation", key="model", previous="openrouter:a", value="b")
    for scope, lock in (("session", services.chat.admission), ("default", services.default_model_lock)):
        async with lock:
            response = await client.put(ROOT + "/models/" + scope, headers=auth_headers, json=change)
            assert response.status_code == 409
    runtime.rpc.request.assert_not_called()


def test_bootstrap_signature_preserves_executable_changes(tmp_path):
    from talaria_server.runtime.default_model import bootstrap_signature

    code = f"root = {str(tmp_path)!r}\nif root:\n    use(root)\n"
    expected = bootstrap_signature(code, tmp_path)
    assert bootstrap_signature("# comment\n" + code.replace("    use", "  use"), tmp_path) == expected
    assert bootstrap_signature(code.replace("use(root)", "other(root)"), tmp_path) != expected
    assert bootstrap_signature(code, tmp_path / "another") != expected
