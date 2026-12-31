"""Keep wire request IDs and responses local to a single stdio connection."""
import asyncio
import re
from dataclasses import dataclass, field

from .acp_events import display


@dataclass
class Permission:
    options: list[str]
    tool_id: str | None
    answer: asyncio.Future = field(default_factory=lambda: asyncio.get_running_loop().create_future())
    sent: asyncio.Event = field(default_factory=asyncio.Event)
    delivered: bool = False


def preview(params, clean):
    tool = params.get("toolCall") or {}
    raw = tool.get("rawInput") or {}
    content = tool.get("content") or []
    title = tool.get("title") or ""
    kind = "command"
    allowed = {"deny", "allow_once", "allow_session"}
    command = raw.get("command") or title or display(content)
    if ("question" in raw or tool.get("kind") == "clarify"
            or str(tool.get("toolCallId")).startswith("clarify-")):
        kind = "clarify"
        command = raw.get("question") or title
        allowed = {"deny", "allow_once"}
    elif tool.get("kind") == "edit" or any(c.get("type") == "diff" for c in content):
        kind = "edit"
        command = display(content) or raw.get("diff") or title
        allowed.discard("allow_session")
    options = {}
    for item in params.get("options", []):
        key = item.get("optionId", "")
        if key in allowed or (kind == "clarify" and re.fullmatch(r"choice-[0-9]+|skip", key)):
            options[key] = clean(item.get("name") or key)
    description = raw.get("description") or title
    if kind == "clarify":
        description = "\n".join(f"{k}: {v}" for k, v in options.items())
    return dict(approval_kind=kind, command=clean(command), description=clean(description),
                tool_name=clean(raw.get("tool_name") or raw.get("tool") or tool.get("kind") or kind)
                if kind != "clarify" else kind,
                why=clean(raw.get("why") or description), allowed_decisions=list(options),
                allow_session="allow_session" in options)
