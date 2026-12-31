"""ACP content blocks and live session updates."""
import base64
import difflib
import io

from PIL import Image, ImageOps
import json
from pathlib import Path

from .context import context_text, _should_inline_text, _decode_text_preview, _extract_charset
from ..hermes import HermesEvent

FRAME_LIMIT = 16 * 1024 * 1024


def _model_image(path, mime, size, budget):
    """Keep originals on disk. Bound encoded previews across the whole ACP request."""
    with path.open("rb") as stream:
        header = stream.read(12)
        signatures = {
            "image/png": header.startswith(b"\x89PNG\r\n\x1a\n"),
            "image/jpeg": header.startswith(b"\xff\xd8\xff"),
            "image/gif": header.startswith((b"GIF87a", b"GIF89a")),
            "image/webp": header.startswith(b"RIFF") and header[8:12] == b"WEBP",
        }
        if not signatures.get(mime):
            raise ValueError("图片格式不支持或文件签名不匹配")
        if size <= budget:
            stream.seek(0)
            data = stream.read(size + 1)
            if len(data) != size:
                raise ValueError("附件已变更，请重新上传")
            return mime, data
    try:
        with Image.open(path) as image:
            if image.width * image.height > 64_000_000:
                raise ValueError("图片像素过大，请缩小尺寸后发送")
            image.thumbnail((2560, 2560))
            preview = ImageOps.exif_transpose(image).convert("RGB")
            for width, quality in ((2560, 88), (1920, 80), (1280, 72), (800, 62), (480, 50)):
                preview.thumbnail((width, width))
                out = io.BytesIO()
                preview.save(out, "JPEG", quality=quality)
                if out.tell() <= budget:
                    return "image/jpeg", out.getvalue()
    except (OSError, Image.DecompressionBombError) as exc:
        raise ValueError("无法生成图片预览，请检查图片格式或尺寸") from exc
    raise ValueError("图片总量超过 ACP 限制，请分开发送")


def prompt_blocks(settings, text, quote, proactive_context, goal_index, attachments):
    context = context_text(text, quote, proactive_context, goal_index)
    blocks = [{"type": "text", "text": context}]
    if len(attachments) > settings.max_turn_attachments:
        raise ValueError(f"单轮最多发送 {settings.max_turn_attachments} 个附件")
    remaining = settings.max_turn_attachment_bytes
    count = sum(a["mime_type"].lower().startswith("image/") for a in attachments)
    # Leave room for JSON framing, context and inline text snippets.
    budget = min(4 * 1024 * 1024, (FRAME_LIMIT - 4 * 1024 * 1024) * 3 // (4 * max(count, 1)))
    if count and budget <= 0:
        raise ValueError("图片总量超过 ACP 帧大小限制")
    for item in attachments:
        try:
            root = settings.attachments_dir.resolve(strict=True)
            path = Path(item["path"]).resolve(strict=True)
            if not path.is_relative_to(root) or not path.is_file():
                raise ValueError("附件路径不在允许的目录内")
            size = path.stat().st_size
            remaining -= size
            if remaining < 0 or size > settings.max_attachment_bytes:
                raise ValueError("单轮附件过大，请分开发送")
            mime = item["mime_type"].partition(";")[0].strip().lower()
            if mime.startswith("image/"):
                mime, raw = _model_image(path, mime, size, budget)
                blocks.append(dict(type="image", mimeType=mime, data=base64.b64encode(raw).decode()))
                continue
            raw = None
            if size <= 65536 and _should_inline_text(mime, path):
                with path.open("rb") as stream:
                    raw = stream.read(size + 1)
                if len(raw) != size:
                    raise ValueError("附件已变更，请重新上传")
        except (OSError, RuntimeError):
            raise ValueError("附件无法安全读取，请重新上传") from None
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
