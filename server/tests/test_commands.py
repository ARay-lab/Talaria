import json

import httpx
import pytest

from talaria_server.hermes.commands import BASELINE_COMMANDS, CommandService
from talaria_server.hermes.parser import HermesEvent


@pytest.mark.asyncio
async def test_list_commands_merges_remote_file_and_baseline(settings, tmp_path):
    manifest = tmp_path / "commands.json"
    manifest.write_text(
        json.dumps(
            [
                {"name": "skills", "description": "file skills command", "args": "[page]"},
                {"name": "myplugin", "description": "file plugin command"},
            ]
        ),
        encoding="utf-8",
    )
    settings.commands_file = manifest

    def handler(request):
        assert request.url.path == "/api/commands"
        assert request.headers["authorization"] == "Bearer hermes-key"
        return httpx.Response(
            200,
            json={
                "commands": [
                    {"name": "status", "description": "remote status"},
                    {"name": "myplugin", "description": "remote plugin command", "source": "plugin"},
                ]
            },
        )

    hermes_client = httpx.AsyncClient(
        base_url="http://hermes.test", transport=httpx.MockTransport(handler)
    )
    service = CommandService(settings, hermes_client=hermes_client)
    commands = await service.list_commands()
    by_name = {c["name"]: c for c in commands}
    assert by_name["status"]["description"] == "remote status"
    assert by_name["myplugin"]["description"] == "remote plugin command"
    assert by_name["skills"]["source"] == "file"
    assert "new" in by_name and "compact" in by_name and "model" in by_name
    await service.close()


@pytest.mark.asyncio
async def test_list_commands_falls_back_when_endpoint_missing(settings):
    def handler(request):
        return httpx.Response(404)

    hermes_client = httpx.AsyncClient(
        base_url="http://hermes.test", transport=httpx.MockTransport(handler)
    )
    service = CommandService(settings, hermes_client=hermes_client)
    commands = await service.list_commands()
    names = {c["name"] for c in commands}
    assert {"new", "compact", "model", "status"}.issubset(names)
    assert BASELINE_COMMANDS
    await service.close()


@pytest.mark.asyncio
async def test_execute_passthrough_unknown_command_unchanged_to_bridge(settings):
    settings.hermes_command_bridge_url = "http://bridge.test"
    seen = []

    def handler(request):
        seen.append((request.method, str(request.url), json.loads(request.content)))
        return httpx.Response(
            200, json={"reply": "executed", "message": {"content_md": "executed"}}
        )

    bridge = httpx.AsyncClient(
        base_url="http://bridge.test", transport=httpx.MockTransport(handler)
    )
    service = CommandService(settings, bridge_client=bridge)
    result = await service.execute("/totally-unknown --flag value", message_id=17)
    assert seen[0][0] == "POST"
    assert seen[0][1].endswith("/api/commands/exec")
    assert seen[0][2]["command"] == "/totally-unknown --flag value"
    assert seen[0][2]["message_id"] == "17"
    assert result["reply"] == "executed"
    await service.close()


@pytest.mark.asyncio
async def test_execute_without_bridge_forwards_raw_text_to_hermes_responses(settings):
    captured = {}

    class FakeHermes:
        async def stream_turn(self, text, **kwargs):
            captured["text"] = text
            captured.update(kwargs)
            yield _ev("delta", "complete text")
            yield HermesEvent(kind="completed", text="complete text", response_id="r1")

    service = CommandService(settings, hermes_client=FakeHermes())
    result = await service.execute("/foo bar", message_id="9")
    assert captured["text"] == "/foo bar"
    assert captured["message_id"] == "9"
    assert result["reply"] == "complete text"


@pytest.mark.asyncio
async def test_execute_fallback_rejects_stream_without_terminal(settings):
    class TruncatedHermes:
        async def stream_turn(self, text, **kwargs):
            yield _ev("delta", "partial")

    service = CommandService(settings, hermes_client=TruncatedHermes())
    with pytest.raises(RuntimeError, match="before completion"):
        await service.execute("/status", message_id="9")


@pytest.mark.asyncio
async def test_execute_fallback_rejects_cancelled_stream(settings):
    class CancelledHermes:
        async def stream_turn(self, text, **kwargs):
            yield _ev("delta", "partial")
            yield HermesEvent(kind="cancelled", error="cancelled upstream")

    service = CommandService(settings, hermes_client=CancelledHermes())
    with pytest.raises(RuntimeError, match="cancelled"):
        await service.execute("/status", message_id="9")


def _ev(kind, text):
    from talaria_server.hermes.parser import HermesEvent

    return HermesEvent(kind=kind, text=text)
