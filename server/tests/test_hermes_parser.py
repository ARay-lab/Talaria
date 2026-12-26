import pytest

from talaria_server.hermes.parser import HermesEvent, iter_hermes_events


async def _aiter(lines):
    for line in lines:
        yield line


def _sse(event: str | None, data: str) -> list[str]:
    lines = []
    if event:
        lines.append(f"event: {event}")
    lines.append(f"data: {data}")
    lines.append("")
    return lines


@pytest.mark.asyncio
async def test_text_deltas_and_completed_are_parsed_without_duplicate_text():
    lines = [": keepalive", ""]
    lines += _sse(
        "response.output_text.delta",
        '{"type":"response.output_text.delta","delta":"Hel"}',
    )
    lines += _sse(
        "response.output_text.delta",
        '{"type":"response.output_text.delta","delta":"lo"}',
    )
    lines += _sse(
        "response.completed",
        '{"type":"response.completed","response":{"id":"resp_1","status":"completed","output":['
        '{"type":"message","role":"assistant","content":[{"type":"output_text","text":"Hello"}]}]}}',
    )
    events = [e async for e in iter_hermes_events(_aiter(lines))]
    assert [e.kind for e in events] == ["delta", "delta", "completed"]
    assert "".join(e.text for e in events if e.kind == "delta") == "Hello"
    assert events[-1].text == "Hello"
    assert events[-1].response_id == "resp_1"


@pytest.mark.asyncio
async def test_function_call_and_output_become_tool_lifecycle():
    lines = []
    lines += _sse(
        "response.output_item.added",
        '{"type":"response.output_item.added","item":{"id":"fc_1","type":"function_call",'
        '"call_id":"call_1","name":"terminal","arguments":"{\\"command\\": \\"ls\\"}"}}',
    )
    lines += _sse(
        "response.output_item.added",
        '{"type":"response.output_item.added","item":{"id":"fco_1","type":"function_call_output",'
        '"call_id":"call_1","output":[{"type":"input_text","text":"a.txt"}]}}',
    )
    lines += _sse(
        "response.completed",
        '{"type":"response.completed","response":{"id":"resp_2","status":"completed","output":[]}}',
    )
    events = [e async for e in iter_hermes_events(_aiter(lines))]
    assert [e.kind for e in events] == ["tool_started", "tool_completed", "completed"]
    assert events[0].tool_name == "terminal"
    assert events[0].tool_call_id == "call_1"
    assert "ls" in events[0].arguments
    assert events[1].output == "a.txt"
    assert events[1].tool_name == "terminal"


@pytest.mark.asyncio
async def test_hermes_tool_progress_custom_events_and_failure_terminal():
    lines = []
    lines += _sse(
        "hermes.tool.progress",
        '{"tool":"web_search","toolCallId":"tc_9","status":"running","label":"search: talaria"}',
    )
    lines += _sse(
        "hermes.tool.progress",
        '{"tool":"web_search","toolCallId":"tc_9","status":"completed"}',
    )
    lines += _sse(
        "response.failed",
        '{"type":"response.failed","response":{"id":"resp_3","status":"failed",'
        '"error":{"message":"upstream exploded"}}}',
    )
    events = [e async for e in iter_hermes_events(_aiter(lines))]
    assert [e.kind for e in events] == ["tool_started", "tool_completed", "failed"]
    assert events[0].tool_name == "web_search"
    assert events[1].tool_call_id == "tc_9"
    assert events[-1].error == "upstream exploded"


@pytest.mark.asyncio
async def test_commentary_message_is_not_folded_into_delta():
    lines = []
    lines += _sse(
        "response.output_item.added",
        '{"type":"response.output_item.added","item":{"id":"msg_comment","type":"message",'
        '"role":"assistant","phase":"commentary","content":[{"type":"output_text","text":"Checking..."}]}}',
    )
    lines += _sse(
        "response.output_text.delta",
        '{"type":"response.output_text.delta","item_id":"msg_comment","delta":" should be ignored"}',
    )
    lines += _sse(
        "response.output_text.delta",
        '{"type":"response.output_text.delta","item_id":"msg_final","delta":"Done"}',
    )
    lines += _sse(
        "response.completed",
        '{"type":"response.completed","response":{"id":"resp_4","status":"completed","output":['
        '{"type":"message","phase":"commentary","content":[{"type":"output_text","text":"Checking..."}]},'
        '{"type":"message","content":[{"type":"output_text","text":"Done"}]}]}}',
    )
    events = [e async for e in iter_hermes_events(_aiter(lines))]
    assert [e.kind for e in events] == ["commentary", "delta", "completed"]
    assert events[0].text == "Checking..."
    assert events[1].text == "Done"
    assert events[2].text == "Done"


@pytest.mark.asyncio
async def test_malformed_json_frame_is_ignored_and_cancelled_maps_to_cancelled():
    lines = [": keepalive", ""]
    lines += _sse("response.output_text.delta", "{not json")
    lines += _sse(
        "response.cancelled",
        '{"type":"response.cancelled","response":{"id":"resp_5","status":"cancelled"}}',
    )
    events = [e async for e in iter_hermes_events(_aiter(lines))]
    assert [e.kind for e in events] == ["cancelled"]
