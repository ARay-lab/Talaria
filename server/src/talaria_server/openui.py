"""Talaria channel capability hint and inline OpenUI block extraction."""

from __future__ import annotations

import hashlib
import json
import re
from dataclasses import dataclass
from typing import Any

from .interactions import (
    _Call,
    _Ref,
    _StatementParser,
    _resolve,
    _scan_statements,
    parse_openui_metadata,
)

TALARIA_CHANNEL_HINT = (
    "[通道能力：Talaria 原生 OpenUI] 当前在 Talaria 客户端对话。"
    "需要用户做选择、确认、填表，或展示指标/表格/链接等结构化信息时，"
    "可在回复中直接输出 ```openui 代码块（单行语句，以 root = Card([...]) 为入口，"
    "支持 Title/Text/Metric/Table/KeyValue/Progress/List/Callout/LinkCard/"
    "ChoiceList/ActionButtons/QuickForm；常规聊天无需使用）。"
)
TALARIA_CHANNEL_HINT_SIGNATURE = hashlib.sha1(
    TALARIA_CHANNEL_HINT.encode("utf-8")
).hexdigest()

_OPEN_FENCE_RE = re.compile(r"^[ ]{0,3}(`{3,}|~{3,})(.*)$")
_CLOSE_FENCE_RE = re.compile(r"^[ ]{0,3}(`{3,}|~{3,})[ \t]*$")
_OPENUI_INFO_TOKENS = frozenset({"openui", "openui-lang"})
_BARE_CALL_PREFIX_RE = re.compile(
    r"^(?:Card|Stack|Row|Grid|Divider|Tabs|Title|Text|Badge|Metric|Progress|"
    r"KeyValue|Table|List|Callout|LinkCard|Image|ActionButtons|ChoiceList|QuickForm)\s*\("
)


@dataclass(slots=True)
class OpenUIExtractionResult:
    content_md: str
    openui_dsl: str | None = None
    content_blocks: list[dict[str, Any]] | None = None
    card_title: str | None = None


def _is_openui_info(info: str, fence_char: str) -> bool:
    if fence_char == "`" and "`" in info:
        return False
    stripped = info.strip()
    if not stripped:
        return False
    token = stripped.split(None, 1)[0].lower()
    return token in _OPENUI_INFO_TOKENS


def _parse_block_defs(raw: str) -> tuple[str, dict[str, Any]] | None:
    cleaned = raw.strip()
    if not cleaned:
        return None

    def try_parse(source: str) -> dict[str, Any]:
        defs: dict[str, Any] = {}
        for stmt in _scan_statements(source):
            try:
                key, val = _StatementParser(stmt).parse()
                defs[key] = val
            except (ValueError, RecursionError):
                continue
        return defs

    defs = try_parse(cleaned)
    if "root" in defs:
        try:
            root = _resolve(defs["root"], defs)
        except RecursionError:
            return None
        return (cleaned, defs) if isinstance(root, _Call) else None
    # A malformed explicit root must not promote a detached action to root.
    if re.search(r"(?m)^\s*root\s*=", cleaned):
        return None
    if not defs and _BARE_CALL_PREFIX_RE.match(cleaned):
        wrapped = f"root = {cleaned}"
        wrapped_defs = try_parse(wrapped)
        if isinstance(wrapped_defs.get("root"), _Call):
            return wrapped, wrapped_defs
    if defs:
        # Dart resolves only an explicit root. Preserve a named card, including
        # any component definitions it references.
        name = next(iter(defs))
        if isinstance(defs[name], _Call):
            return f"root = {name}\n{cleaned}", {"root": _Ref(name), **defs}
    return None


def _serialize_value(value: Any, rename: dict[str, str]) -> str:
    if isinstance(value, _Ref):
        return rename.get(value.name, value.name)
    if isinstance(value, _Call):
        args: list[str] = [_serialize_value(item, rename) for item in value.positional]
        for key, item in value.named.items():
            args.append(f"{key}: {_serialize_value(item, rename)}")
        return f"{value.name}({', '.join(args)})"
    if isinstance(value, list):
        return "[" + ", ".join(_serialize_value(item, rename) for item in value) + "]"
    if isinstance(value, dict):
        entries = [
            f"{json.dumps(str(k), ensure_ascii=False)}: {_serialize_value(v, rename)}"
            for k, v in value.items()
        ]
        return "{" + ", ".join(entries) + "}"
    if isinstance(value, bool):
        return "true" if value else "false"
    if value is None:
        return "null"
    if isinstance(value, (int, float)):
        return str(value)
    return json.dumps(str(value), ensure_ascii=False)


def _merge_openui_blocks(blocks: list[tuple[str, dict[str, Any]]]) -> str:
    if len(blocks) == 1:
        return blocks[0][0]
    root_refs: list[str] = []
    statements: list[str] = []
    for index, (_dsl, defs) in enumerate(blocks):
        prefix = f"b{index}_"
        rename = {name: f"{prefix}{name}" for name in defs}
        for name, val in defs.items():
            statements.append(f"{rename[name]} = {_serialize_value(val, rename)}")
        if "root" in defs:
            root_refs.append(rename["root"])
        elif defs:
            first_name = next(iter(defs))
            root_refs.append(rename[first_name])
    if not root_refs:
        return blocks[0][0]
    return "\n".join([f"root = Stack([{', '.join(root_refs)}])", *statements])


def _clean_markdown(text: str) -> str:
    # Trim separators only. Indentation, hard breaks and fenced examples
    # inside a Markdown section are significant.
    return text.strip("\r\n") if text.strip() else ""


def extract_inline_openui(text: str) -> OpenUIExtractionResult:
    """Extract fenced ```openui blocks while preserving interleaved block order.

    Nested ```openui blocks inside outer non-OpenUI code fences (for example
    ````markdown ... ```openui ... ````) are preserved verbatim as Markdown.
    """
    if not text or ("```" not in text and "~~~" not in text):
        return OpenUIExtractionResult(content_md=text)

    lines = text.splitlines(keepends=True)
    raw_blocks: list[tuple[str, Any]] = []  # ("markdown", str) | ("openui", (dsl, defs))
    md_buf: list[str] = []
    openui_buf: list[str] = []

    in_fence = False
    in_openui = False
    fence_char = ""
    fence_len = 0
    stripped_empty_openui = False

    def flush_md() -> None:
        if not md_buf:
            return
        chunk = "".join(md_buf)
        md_buf.clear()
        raw_blocks.append(("markdown", chunk))

    for raw_line in lines:
        line_no_nl = raw_line.rstrip("\r\n")
        if not in_fence:
            match = _OPEN_FENCE_RE.match(line_no_nl)
            if match:
                token = match.group(1)
                info = match.group(2)
                if token[0] == "`" and "`" in info:
                    md_buf.append(raw_line)
                    continue
                in_fence = True
                fence_char = token[0]
                fence_len = len(token)
                if _is_openui_info(info, fence_char):
                    in_openui = True
                    openui_buf.clear()
                else:
                    in_openui = False
                    md_buf.append(raw_line)
                continue
            md_buf.append(raw_line)
            continue

        close_match = _CLOSE_FENCE_RE.match(line_no_nl)
        is_closing = (
            close_match is not None
            and close_match.group(1)[0] == fence_char
            and len(close_match.group(1)) >= fence_len
        )
        if in_openui:
            if is_closing:
                body = "".join(openui_buf)
                openui_buf.clear()
                in_fence = False
                in_openui = False
                fence_char = ""
                fence_len = 0
                if not body.strip():
                    flush_md()
                    stripped_empty_openui = True
                    continue
                parsed = _parse_block_defs(body)
                if parsed is not None:
                    flush_md()
                    raw_blocks.append(("openui", parsed))
                else:
                    stripped_empty_openui = True
                    md_buf.append("[卡片内容不完整]\n")
                continue
            openui_buf.append(raw_line)
        else:
            md_buf.append(raw_line)
            if is_closing:
                in_fence = False
                fence_char = ""
                fence_len = 0

    if in_fence and in_openui:
        body = "".join(openui_buf)
        parsed = _parse_block_defs(body)
        if parsed is not None and "root" in parsed[1]:
            flush_md()
            raw_blocks.append(("openui", parsed))
        elif not body.strip():
            stripped_empty_openui = True
        else:
            stripped_empty_openui = True
            md_buf.append("[卡片内容不完整]")

    flush_md()

    openui_entries: list[tuple[str, dict[str, Any]]] = [
        item for kind, item in raw_blocks if kind == "openui"
    ]
    if not openui_entries:
        if stripped_empty_openui:
            cleaned = "\n\n".join(
                _clean_markdown(item) for kind, item in raw_blocks if kind == "markdown" and item.strip()
            )
            return OpenUIExtractionResult(content_md=cleaned)
        return OpenUIExtractionResult(content_md=text)

    content_blocks: list[dict[str, Any]] = []
    md_parts: list[str] = []
    for kind, payload in raw_blocks:
        if kind == "markdown":
            cleaned = _clean_markdown(payload)
            if not cleaned:
                continue
            if content_blocks and content_blocks[-1]["type"] == "markdown":
                content_blocks[-1]["content"] = (
                    content_blocks[-1]["content"] + "\n\n" + cleaned
                )
                md_parts[-1] = content_blocks[-1]["content"]
            else:
                content_blocks.append({"type": "markdown", "content": cleaned})
                md_parts.append(cleaned)
        else:
            dsl = payload[0]
            content_blocks.append({"type": "openui", "dsl": dsl})

    merged_dsl = _merge_openui_blocks(openui_entries)
    try:
        card_title = parse_openui_metadata(merged_dsl).card_title
    except RecursionError:
        card_title = None
    return OpenUIExtractionResult(
        content_md="\n\n".join(md_parts),
        openui_dsl=merged_dsl,
        content_blocks=content_blocks,
        card_title=card_title,
    )
