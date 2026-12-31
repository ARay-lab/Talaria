"""ACP content blocks and live session updates."""
import base64
import difflib
import json
from pathlib import Path

from .context import context_text, _should_inline_text, _decode_text_preview, _extract_charset
from ..hermes import HermesEvent

FRAME_LIMIT = 16 * 1024 * 1024


def prompt_blocks(settings, text, quote, proactive_context, goal_index, attachments):
    context = context_text(text, quote, proactive_context, goal_index)
    blocks = [{"type": "text", "text": context}]
    if len(attachments) > 10:
        raise ValueError("单轮最多发送 10 个附件")
    remaining = settings.max_attachment_bytes
    frame_remaining = FRAME_LIMIT
    for item in attachments:
        try:
            root = settings.attachments_dir.resolve(strict=True)
            path = Path(item["path"]).resolve(strict=True)
            if not path.is_relative_to(root) or not path.is_file():
                raise ValueError("附件路径不在允许的目录内")
            size = path.stat().st_size
            remaining -= size
            if remaining < 0:
                raise ValueError("单轮附件过大，请分开发送")
            mime = item["mime_type"].partition(";")[0].strip().lower()
            image = mime.startswith("image/")
            if image:
                frame_remaining -= 4 * ((size + 2) // 3)
            if frame_remaining < 0:
                raise ValueError("图片编码后超过 ACP 帧大小限制")
            with path.open("rb") as stream:
                raw = stream.read(size + 1) if image or size <= 65536 else None
            if raw is not None and len(raw) != size:
                raise ValueError("附件已变更，请重新上传")
        except (OSError, RuntimeError):
            raise ValueError("附件无法安全读取，请重新上传") from None
        if image:
            valid = {
                "image/png": raw.startswith(b"\x89PNG\r\n\x1a\n"),
                "image/jpeg": raw.startswith(b"\xff\xd8\xff"),
                "image/gif": raw.startswith((b"GIF87a", b"GIF89a")),
                "image/webp": raw.startswith(b"RIFF") and raw[8:12] == b"WEBP",
            }
            if not valid.get(mime):
                raise ValueError("图片格式不支持或文件签名不匹配")
            blocks.append(dict(type="image", mimeType=mime, data=base64.b64encode(raw).decode()))
            continue
        note = f"附件 {item['filename']} ({mime}, {size} bytes) 本地路径: {path}"
        if raw is not None and b"\0" not in raw and _should_inline_text(mime, path):
            decoded = _decode_text_preview(raw, truncated=False,
                                           preferred_charset=_extract_charset(item["mime_type"]))
            if decoded is not None:
                note += "\n" + decoded
        blocks.append(dict(type="text", text=note))
    return blocks


def _format_diff(item: dict) -> str:
    path = str(item.get("path") or "").strip()
    old_text = item.get("oldText")
    new_text = item.get("newText")
    old_str = old_text if isinstance(old_text, str) else ""
    new_str = new_text if isinstance(new_text, str) else ""
    if not old_str:
        return new_str or path
    diff_lines = list(
        difflib.unified_diff(
            old_str.splitlines(),
            new_str.splitlines(),
            fromfile=path or "before",
            tofile=path or "after",
            n=2,
            lineterm="",
        )
    )
    if diff_lines:
        return "\n".join(diff_lines)
    return new_str or old_str or path


def display(value):
    if isinstance(value, str):
        return value
    if isinstance(value, list):
        return "\n".join(part for part in (display(item) for item in value) if part)
    if isinstance(value, dict):
        kind = value.get("type")
        if kind in ("content", "text"):
            return display(value.get("content", value.get("text")))
        if kind == "diff":
            return _format_diff(value)
    return json.dumps(value, ensure_ascii=False) if value is not None else ""


def events(update):
    kind = update.get("sessionUpdate")
    if kind in ("agent_message_chunk", "agent_thought_chunk"):
        content = update.get("content") or {}
        if content.get("type") == "text":
            yield HermesEvent("delta" if kind == "agent_message_chunk" else "reasoning",
                              text=content["text"])
    elif kind in ("tool_call", "tool_call_update"):
        fields = dict(tool_call_id=update.get("toolCallId"), tool_name=update.get("title"),
                      arguments=display(update.get("rawInput")))
        if kind == "tool_call":
            yield HermesEvent("tool_started", **fields)
        if update.get("status") in ("completed", "failed"):
            output = display(update.get("rawOutput") or update.get("content"))
            error = (output or "工具调用失败") if update["status"] == "failed" else None
            yield HermesEvent("tool_completed", **fields, output=output, error=error)
