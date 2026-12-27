from __future__ import annotations

import json
from dataclasses import dataclass
from typing import Any, AsyncIterable, AsyncIterator


@dataclass(slots=True)
class HermesEvent:
    kind: str
    text: str = ""
    tool_call_id: str | None = None
    tool_name: str | None = None
    arguments: str = ""
    output: str = ""
    response_id: str | None = None
    error: str | None = None


def _extract_text(value: Any) -> str:
    if value is None:
        return ""
    if isinstance(value, str):
        return value
    if isinstance(value, list):
        parts: list[str] = []
        for item in value:
            if isinstance(item, str):
                parts.append(item)
            elif isinstance(item, dict):
                text = item.get("text")
                if isinstance(text, str):
                    parts.append(text)
                elif item.get("type") in {"input_text", "output_text"} and isinstance(
                    item.get("content"), str
                ):
                    parts.append(item["content"])
        return "".join(parts)
    if isinstance(value, dict):
        if isinstance(value.get("text"), str):
            return value["text"]
        if "content" in value:
            return _extract_text(value["content"])
    return str(value)


def response_text(response: dict[str, Any]) -> str:
    texts: list[str] = []
    for item in response.get("output") or []:
        if not isinstance(item, dict):
            continue
        if item.get("type") not in {"message", None}:
            continue
        if item.get("phase") == "commentary":
            continue
        text = _extract_text(item.get("content"))
        if text:
            texts.append(text)
    if texts:
        return "\n".join(texts)
    if isinstance(response.get("output_text"), str):
        return response["output_text"]
    return ""


def _error_message(payload: dict[str, Any], fallback: str = "Hermes request failed") -> str:
    response = payload.get("response") if isinstance(payload.get("response"), dict) else {}
    error = response.get("error") or payload.get("error")
    if isinstance(error, dict):
        return str(error.get("message") or error.get("code") or fallback)
    if isinstance(error, str) and error:
        return error
    if isinstance(payload.get("message"), str) and payload["message"]:
        return payload["message"]
    return fallback


class _ParserState:
    def __init__(self) -> None:
        self.tool_names: dict[str, str] = {}
        self.commentary_ids: set[str] = set()
        self.emitted_commentary: set[str] = set()
        self.tool_output_seen: set[str] = set()


def _dispatch_frame(
    event_name: str | None, data_lines: list[str], state: _ParserState
) -> list[HermesEvent]:
    if not data_lines:
        return []
    raw = "\n".join(data_lines).strip()
    if not raw:
        return []
    try:
        payload = json.loads(raw)
    except (json.JSONDecodeError, TypeError):
        return []
    if not isinstance(payload, dict):
        return []

    frame_type = str(payload.get("type") or event_name or "")
    events: list[HermesEvent] = []

    if frame_type == "response.created":
        return [HermesEvent(kind="created", response_id=(payload.get("response") or {}).get("id"))]

    if frame_type == "response.output_text.delta":
        item_id = payload.get("item_id")
        if item_id in state.commentary_ids:
            return []
        delta = payload.get("delta")
        if isinstance(delta, str) and delta:
            events.append(HermesEvent(kind="delta", text=delta))
        return events

    if frame_type == "response.reasoning_summary_text.delta":
        delta = payload.get("delta")
        if isinstance(delta, str) and delta:
            events.append(HermesEvent(kind="reasoning", text=delta))
        return events

    if frame_type == "response.output_item.added":
        item = payload.get("item") or {}
        item_type = item.get("type")
        call_id = item.get("call_id") or item.get("id")
        if item_type == "function_call":
            name = item.get("name") or "tool"
            arguments = item.get("arguments") or ""
            if call_id:
                state.tool_names[call_id] = name
            events.append(
                HermesEvent(
                    kind="tool_started",
                    tool_name=name,
                    tool_call_id=call_id,
                    arguments=arguments
                    if isinstance(arguments, str)
                    else json.dumps(arguments, ensure_ascii=False),
                )
            )
        elif item_type == "function_call_output":
            output = _extract_text(item.get("output"))
            if call_id:
                state.tool_output_seen.add(call_id)
            events.append(
                HermesEvent(
                    kind="tool_completed",
                    tool_name=state.tool_names.get(call_id or ""),
                    tool_call_id=call_id,
                    output=output,
                )
            )
        elif item_type == "message" and item.get("phase") == "commentary":
            item_id = str(item.get("id") or f"commentary-{len(state.commentary_ids)}")
            state.commentary_ids.add(item_id)
            text = _extract_text(item.get("content"))
            if text:
                state.emitted_commentary.add(item_id)
                events.append(
                    HermesEvent(kind="commentary", text=text, response_id=payload.get("response_id"))
                )
        return events

    if frame_type == "response.output_item.done":
        item = payload.get("item") or {}
        if item.get("type") == "message" and item.get("phase") == "commentary":
            item_id = str(item.get("id") or "commentary")
            text = _extract_text(item.get("content"))
            if text and item_id not in state.emitted_commentary:
                state.emitted_commentary.add(item_id)
                events.append(HermesEvent(kind="commentary", text=text))
        elif item.get("type") == "function_call_output":
            call_id = item.get("call_id") or item.get("id")
            if call_id and call_id not in state.tool_output_seen:
                state.tool_output_seen.add(call_id)
                events.append(
                    HermesEvent(
                        kind="tool_completed",
                        tool_name=state.tool_names.get(call_id),
                        tool_call_id=call_id,
                        output=_extract_text(item.get("output")),
                    )
                )
        return events

    if frame_type == "hermes.tool.progress":
        tool_name = payload.get("tool") or "tool"
        call_id = payload.get("toolCallId") or payload.get("tool_call_id")
        status = str(payload.get("status") or "running")
        if call_id:
            state.tool_names[call_id] = tool_name
        if status in {"completed", "failed", "error"}:
            events.append(
                HermesEvent(
                    kind="tool_completed",
                    tool_name=tool_name,
                    tool_call_id=call_id,
                    output=str(payload.get("label") or ""),
                    error=_error_message(payload) if status != "completed" else None,
                )
            )
        else:
            events.append(
                HermesEvent(
                    kind="tool_started",
                    tool_name=tool_name,
                    tool_call_id=call_id,
                    arguments=str(payload.get("label") or ""),
                )
            )
        return events

    if frame_type == "hermes.status":
        text = str(payload.get("message") or payload.get("text") or payload.get("status") or "")
        if text:
            events.append(HermesEvent(kind="commentary", text=text))
        return events

    if frame_type in {"response.completed", "response.incomplete"}:
        response = payload.get("response") if isinstance(payload.get("response"), dict) else payload
        status = response.get("status")
        response_id = response.get("id")
        if frame_type == "response.incomplete" or status == "incomplete":
            return [
                HermesEvent(
                    kind="failed",
                    response_id=response_id,
                    text=response_text(response),
                    error="回复不完整",
                )
            ]
        if status == "failed":
            return [
                HermesEvent(
                    kind="failed",
                    response_id=response_id,
                    error=_error_message(payload, "Hermes run failed"),
                )
            ]
        if status == "cancelled":
            return [
                HermesEvent(
                    kind="cancelled", response_id=response_id, error=_error_message(payload, "cancelled")
                )
            ]
        return [
            HermesEvent(
                kind="completed",
                text=response_text(response),
                response_id=response_id,
            )
        ]

    if frame_type == "response.failed":
        response = payload.get("response") if isinstance(payload.get("response"), dict) else {}
        return [
            HermesEvent(
                kind="failed",
                response_id=response.get("id"),
                error=_error_message(payload, "Hermes run failed"),
            )
        ]

    if frame_type in {"response.cancelled", "response.canceled"}:
        response = payload.get("response") if isinstance(payload.get("response"), dict) else {}
        return [
            HermesEvent(
                kind="cancelled",
                response_id=response.get("id"),
                error=_error_message(payload, "cancelled"),
            )
        ]

    if frame_type == "error":
        return [HermesEvent(kind="failed", error=_error_message(payload, "Hermes stream error"))]

    return []


async def iter_hermes_events(lines: AsyncIterable[str]) -> AsyncIterator[HermesEvent]:
    """Parse Hermes Responses/Chat SSE lines with keepalive and custom-event tolerance."""

    state = _ParserState()
    event_name: str | None = None
    data_lines: list[str] = []

    async for raw_line in lines:
        line = raw_line.rstrip("\r\n")
        if line == "":
            for event in _dispatch_frame(event_name, data_lines, state):
                yield event
            event_name = None
            data_lines = []
            continue
        if line.startswith(":"):
            continue  # SSE comment / keepalive
        if line.startswith("event:"):
            event_name = line[6:].strip()
        elif line.startswith("data:"):
            data_lines.append(line[5:].lstrip())

    if data_lines:
        for event in _dispatch_frame(event_name, data_lines, state):
            yield event
