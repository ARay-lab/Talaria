from __future__ import annotations

import json
from dataclasses import dataclass
from datetime import datetime, timezone
from typing import Any, AsyncIterable, AsyncIterator


_HERMES_CHOICE_TO_DECISION: dict[str, str] = {
    "once": "allow_once",
    "approve": "allow_once",
    "approved": "allow_once",
    "allow": "allow_once",
    "allow_once": "allow_once",
    "session": "allow_session",
    "always": "allow_session",
    "allow_session": "allow_session",
    "deny": "deny",
}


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
    approval: dict[str, Any] | None = None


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
    raw_output = response.get("output")
    if isinstance(raw_output, str):
        return raw_output
    texts: list[str] = []
    for item in raw_output or []:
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


class HermesParserState:
    def __init__(self, run_id: str | None = None) -> None:
        self.run_id = run_id
        self.last_seq = -1
        self.replay_safe = True
        self.tool_names: dict[str, str] = {}
        self.commentary_ids: set[str] = set()
        self.emitted_commentary: set[str] = set()
        self.tool_output_seen: set[str] = set()
        self.last_tool_name: str | None = None


def _parse_timeout_seconds(value: Any) -> int | None:
    if isinstance(value, bool) or value is None:
        return None
    try:
        parsed = int(float(value))
    except (TypeError, ValueError, OverflowError):
        return None
    return max(0, parsed)


def _parse_expires_at(value: Any) -> str | None:
    if value is None or isinstance(value, bool):
        return None
    if isinstance(value, (int, float)):
        if value <= 0:
            return None
        try:
            return datetime.fromtimestamp(float(value), tz=timezone.utc).isoformat(
                timespec="milliseconds"
            )
        except (ValueError, OverflowError, OSError):
            return None
    if isinstance(value, str) and value.strip():
        return value.strip()
    return None


def normalize_approval_request(
    payload: dict[str, Any], state: HermesParserState
) -> dict[str, Any]:
    request_id = str(payload.get("request_id") or payload.get("prompt_id") or "").strip()
    run_id = str(payload.get("run_id") or payload.get("response_id") or "").strip()
    raw_gen = payload.get("execution_generation")
    execution_generation = (
        raw_gen if isinstance(raw_gen, int) and not isinstance(raw_gen, bool) else None
    )
    pattern_key = str(payload.get("pattern_key") or "").strip()
    approval_kind = str(payload.get("approval_kind") or "").strip()
    tool_name = str(payload.get("tool_name") or payload.get("tool") or "").strip()
    if not tool_name:
        if pattern_key == "execute_code":
            tool_name = "execute_code"
        elif approval_kind:
            tool_name = approval_kind
        elif state.last_tool_name:
            tool_name = state.last_tool_name
        elif pattern_key:
            tool_name = pattern_key
        else:
            tool_name = "dangerous_tool"
    raw_command = (
        payload.get("command")
        or payload.get("code")
        or payload.get("display_target")
    )
    if not raw_command and payload.get("effect") is not None:
        effect = payload.get("effect")
        raw_command = (
            effect
            if isinstance(effect, str)
            else json.dumps(effect, ensure_ascii=False, indent=2)
        )
    if not raw_command and payload.get("edit") is not None:
        edit = payload.get("edit")
        raw_command = (
            edit
            if isinstance(edit, str)
            else json.dumps(edit, ensure_ascii=False, indent=2)
        )
    command = str(raw_command or "")
    description = str(payload.get("description") or payload.get("reason") or "").strip()
    why = str(payload.get("why") or "").strip()
    raw_choices = payload.get("choices")
    if isinstance(raw_choices, list) and raw_choices:
        normalized_choices = [str(c).strip().lower() for c in raw_choices if isinstance(c, str)]
        allow_session = "session" in normalized_choices or "allow_session" in normalized_choices
    else:
        allow_session = (
            payload.get("allow_session") is not False and not bool(payload.get("smart_denied"))
        )
    raw_timeout = payload.get("timeout_s")
    if raw_timeout is None:
        raw_timeout = payload.get("timeout_seconds")
    if raw_timeout is None:
        raw_timeout = payload.get("remaining_s")
    timeout_seconds = _parse_timeout_seconds(raw_timeout)
    raw_expires = payload.get("expires_at")
    if raw_expires is None:
        raw_expires = payload.get("deadline_at")
    # Replaying a non-authority prompt must not restart the approval clock.
    stamp = payload.get("timestamp")
    if raw_expires is None and timeout_seconds is not None and isinstance(stamp, (int, float)):
        raw_expires = stamp + timeout_seconds
    expires_at = _parse_expires_at(raw_expires)
    return {
        "request_id": request_id,
        "run_id": run_id,
        "execution_generation": execution_generation,
        "tool_name": tool_name,
        "command": command,
        "description": description,
        "why": why,
        "pattern_key": pattern_key,
        "allow_session": allow_session,
        "timeout_seconds": timeout_seconds,
        "expires_at": expires_at,
    }


def _normalize_approval_resolved(payload: dict[str, Any]) -> dict[str, Any]:
    request_id = str(payload.get("request_id") or payload.get("prompt_id") or "").strip()
    run_id = str(payload.get("run_id") or payload.get("response_id") or "").strip()
    choice = str(payload.get("choice") or payload.get("decision") or "").strip().lower()
    decision = _HERMES_CHOICE_TO_DECISION.get(choice)
    outcome = str(payload.get("outcome") or payload.get("status") or "").strip().lower()
    cancelled_raw = payload.get("cancelled")
    expired = bool(payload.get("expired")) or outcome in {"timeout", "expired"}
    cancelled = bool(cancelled_raw) or outcome == "cancelled"
    reason_raw = payload.get("reason")
    if not reason_raw and isinstance(cancelled_raw, str):
        reason_raw = cancelled_raw
    reason = str(reason_raw).strip() if reason_raw else None
    return {
        "request_id": request_id,
        "run_id": run_id,
        "choice": choice or None,
        "decision": decision,
        "expired": expired,
        "cancelled": cancelled,
        "reason": reason,
    }


def _dispatch_frame(
    event_name: str | None, data_lines: list[str], state: HermesParserState,
    event_id: int | None = None,
) -> list[HermesEvent]:
    if not data_lines:
        return []
    raw = "\n".join(data_lines).strip()
    if not raw or raw == "[DONE]":
        return []
    try:
        payload = json.loads(raw)
    except (json.JSONDecodeError, TypeError):
        return []
    if not isinstance(payload, dict):
        return []

    # Reject foreign frames before advancing either the replay cursor or
    # tool metadata. Older gateways may only provide the SSE id field.
    if state.run_id and payload.get("run_id", state.run_id) != state.run_id:
        return []
    seq = payload.get("seq")
    if type(seq) is not int:
        seq = event_id
    if (state.run_id or "run_id" in payload) and seq is not None:
        if seq <= state.last_seq:
            return []
        state.last_seq = seq
    frame_type = str(payload.get("event") or payload.get("type") or event_name or "")
    run_id = payload.get("run_id") if isinstance(payload.get("run_id"), str) else None
    events: list[HermesEvent] = []

    if frame_type == "replay.truncated":
        return [HermesEvent(kind="replay_truncated", response_id=run_id)]

    if frame_type == "approval.request":
        approval = normalize_approval_request(payload, state)
        return [
            HermesEvent(
                kind="approval_required",
                response_id=run_id or approval.get("run_id") or None,
                approval=approval,
            )
        ]

    if frame_type in {"approval.responded", "approval.settled", "approval.resolved"}:
        approval = _normalize_approval_resolved(payload)
        if not approval["request_id"]:
            # Only the legacy FIFO endpoint permits an untargeted response.
            count = payload.get("resolved", 1)
            if frame_type != "approval.responded" or type(count) is not int or count < 1:
                return []
            approval["resolved_count"] = count
        return [
            HermesEvent(
                kind="approval_resolved",
                response_id=run_id or approval.get("run_id") or None,
                approval=approval,
            )
        ]

    if frame_type == "message.delta":
        delta = payload.get("delta")
        if isinstance(delta, str) and delta:
            if seq is None:
                state.replay_safe = False
            return [HermesEvent(kind="delta", text=delta, response_id=run_id)]
        return []

    if frame_type == "reasoning.available":
        return [HermesEvent(kind="reasoning", text=str(payload.get("text") or ""))]

    if frame_type == "message.interim" and not payload.get("already_streamed"):
        text = str(payload.get("text") or "").strip()
        if text:
            return [HermesEvent(kind="commentary", text=text, response_id=run_id)]
        return []

    if seq is None and frame_type in {"tool.started", "tool.completed"}:
        state.replay_safe = False

    if frame_type == "tool.started":
        name = str(payload.get("tool") or payload.get("name") or "tool")
        call_id = payload.get("tool_call_id") or payload.get("toolCallId")
        preview = str(payload.get("preview") or payload.get("arguments") or "")
        state.last_tool_name = name
        if call_id:
            state.tool_names[call_id] = name
        return [
            HermesEvent(
                kind="tool_started",
                tool_name=name,
                tool_call_id=call_id,
                arguments=preview,
                response_id=run_id,
            )
        ]

    if frame_type == "tool.completed":
        call_id = payload.get("tool_call_id") or payload.get("toolCallId")
        name = str(payload.get("tool") or payload.get("name") or state.tool_names.get(call_id or "") or "tool")
        is_error = bool(payload.get("error") or payload.get("is_error"))
        preview = str(payload.get("preview") or payload.get("output") or "")
        return [
            HermesEvent(
                kind="tool_completed",
                tool_name=name,
                tool_call_id=call_id,
                output=preview,
                error=(preview or "工具执行失败") if is_error else None,
                response_id=run_id,
            )
        ]

    if frame_type == "run.completed":
        return [
            HermesEvent(
                kind="completed",
                text=str(payload.get("output") or ""),
                response_id=run_id,
            )
        ]

    if frame_type == "run.failed":
        return [
            HermesEvent(
                kind="failed",
                response_id=run_id,
                text=response_text(payload),
                error=_error_message(payload, "Hermes run failed"),
            )
        ]

    if frame_type in {"run.cancelled", "run.interrupted"}:
        return [
            HermesEvent(
                kind="cancelled",
                response_id=run_id,
                error=_error_message(payload, "cancelled"),
            )
        ]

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
            state.last_tool_name = name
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


async def iter_hermes_events(
    lines: AsyncIterable[str], *, state: HermesParserState | None = None
) -> AsyncIterator[HermesEvent]:
    """Parse Hermes Responses/Chat SSE lines with keepalive and custom-event tolerance."""

    state = state or HermesParserState()
    event_name: str | None = None
    event_id: int | None = None
    data_lines: list[str] = []

    async for raw_line in lines:
        line = raw_line.rstrip("\r\n")
        if line == "":
            for event in _dispatch_frame(event_name, data_lines, state, event_id):
                yield event
            event_name = None
            event_id = None
            data_lines = []
            continue
        if line.startswith(":"):
            continue  # SSE comment / keepalive
        if line.startswith("event:"):
            event_name = line[6:].strip()
        elif line.startswith("id:"):
            value = line[3:].strip()
            event_id = int(value) if value.isdecimal() and len(value) <= 20 else None
        elif line.startswith("data:"):
            data_lines.append(line[5:].lstrip())

    if data_lines:
        for event in _dispatch_frame(event_name, data_lines, state, event_id):
            yield event
