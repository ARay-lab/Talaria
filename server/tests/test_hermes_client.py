import json

import httpx
import pytest

from talaria_server.hermes.client import HermesClient
from talaria_server.hermes.parser import HermesEvent


def _stream_body():
    return "\n".join(
        [
            ": keepalive",
            "",
            "event: response.output_text.delta",
            'data: {"type":"response.output_text.delta","delta":"Hi"}',
            "",
            "event: response.completed",
            'data: {"type":"response.completed","response":{"id":"resp_9","status":"completed","output":['
            '{"type":"message","content":[{"type":"output_text","text":"Hi there"}]}]}}',
            "",
        ]
    )


@pytest.mark.asyncio
async def test_stream_turn_sends_responses_payload_and_headers(settings):
    captured = {}

    def handler(request: httpx.Request) -> httpx.Response:
        captured["path"] = request.url.path
        captured["headers"] = {k.lower(): v for k, v in request.headers.items()}
        captured["json"] = json.loads(request.content)
        return httpx.Response(
            200, headers={"content-type": "text/event-stream"}, content=_stream_body().encode()
        )

    transport = httpx.MockTransport(handler)
    client = HermesClient(settings, transport=transport)
    events = [
        e
        async for e in client.stream_turn(
            "hello",
            segment_external_id="seg-1",
            message_id="42",
            quote={"title": "Feed"},
            attachment_names=["a.png"],
        )
    ]
    assert captured["path"] == "/v1/responses"
    assert captured["json"]["stream"] is True
    assert captured["json"]["store"] is True
    assert captured["json"]["conversation"] == "talaria-seg-1"
    assert "hello" in captured["json"]["input"]
    assert "Feed" in captured["json"]["input"]
    assert "a.png" in captured["json"]["input"]
    assert captured["headers"]["authorization"] == "Bearer hermes-key"
    assert captured["headers"]["x-hermes-session-key"] == "talaria-test"
    assert captured["headers"]["idempotency-key"] == "42"
    assert [e.kind for e in events] == ["delta", "completed"]
    assert events[-1].text == "Hi there"
    await client.close()


@pytest.mark.asyncio
async def test_health_and_models_and_stop(settings):
    calls = []

    def handler(request: httpx.Request) -> httpx.Response:
        calls.append((request.method, request.url.path))
        if request.url.path == "/health":
            return httpx.Response(200, json={"status": "ok"})
        if request.url.path == "/v1/models":
            return httpx.Response(200, json={"data": [{"id": "hermes-agent"}]})
        if request.method == "DELETE" and request.url.path == "/v1/responses/resp_1":
            return httpx.Response(200, json={"deleted": True})
        return httpx.Response(404)

    client = HermesClient(settings, transport=httpx.MockTransport(handler))
    assert await client.health() == {"status": "ok", "reachable": True}
    assert await client.list_models() == ["hermes-agent"]
    assert await client.stop("resp_1") is True
    assert ("DELETE", "/v1/responses/resp_1") in calls
    await client.close()


@pytest.mark.asyncio
async def test_stream_error_raises_hermes_error(settings):
    def handler(request):
        return httpx.Response(500, json={"error": {"message": "boom"}})

    client = HermesClient(settings, transport=httpx.MockTransport(handler))
    with pytest.raises(Exception) as exc:
        async for _ in client.stream_turn("hi", segment_external_id="s", message_id="1"):
            pass
    assert "500" in str(exc.value) or "boom" in str(exc.value)
    await client.close()
