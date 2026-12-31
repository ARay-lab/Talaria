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


def _edit_description(title: str, content: list) -> str:
    diff_block = next(
        (c for c in content if isinstance(c, dict) and c.get("type") == "diff"),
        None,
    )
    diff_path = str(diff_block.get("path") or "").strip() if diff_block else ""
    is_new_file = bool(
        diff_block is not None
        and not (isinstance(diff_block.get("oldText"), str) and diff_block.get("oldText"))
        and isinstance(diff_block.get("newText"), str)
    )
    prefix = "Approve edit: "
    if title.startswith(prefix):
        target = title[len(prefix):].strip() or diff_path
        if target:
            return f"{'新建文件' if is_new_file else '编辑文件'}：{target}"
    if title:
        return title
    if diff_path:
        return f"{'新建文件' if is_new_file else '编辑文件'}：{diff_path}"
    return ""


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
    elif tool.get("kind") == "edit" or any(
        isinstance(c, dict) and c.get("type") == "diff" for c in content
    ):
        kind = "edit"
        command = display(content) or raw.get("diff") or title
        allowed.discard("allow_session")
    options = {}
    for item in params.get("options", []):
        key = item.get("optionId", "")
        if key in allowed or (kind == "clarify" and re.fullmatch(r"choice-[0-9]+|skip", key)):
            options[key] = clean(item.get("name") or key)
    description = raw.get("description") or (
        _edit_description(title, content) if kind == "edit" else title
    )
    if kind == "clarify":
        description = "\n".join(f"{k}: {v}" for k, v in options.items())
    return dict(approval_kind=kind, command=clean(command), description=clean(description),
                tool_name=clean(raw.get("tool_name") or raw.get("tool") or tool.get("kind") or kind)
                if kind != "clarify" else kind,
                why=clean(raw.get("why") or description), allowed_decisions=list(options),
                allow_session="allow_session" in options)
