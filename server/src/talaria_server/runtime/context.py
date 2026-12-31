"""Bounded dynamic context and attachment decoding for ACP prompts."""
import codecs
from pathlib import Path
from typing import Any


TEXT_ATTACHMENT_SUFFIXES = frozenset(
    {
        ".md",
        ".txt",
        ".csv",
        ".tsv",
        ".json",
        ".yaml",
        ".yml",
        ".xml",
        ".log",
        ".ini",
        ".cfg",
        ".conf",
        ".toml",
        ".py",
        ".js",
        ".ts",
        ".sh",
        ".sql",
        ".html",
        ".css",
    }
)

TEXT_APPLICATION_MIMES = frozenset(
    {
        "application/json",
        "application/xml",
        "application/javascript",
        "application/x-javascript",
        "application/yaml",
        "application/x-yaml",
        "application/toml",
        "application/sql",
        "application/x-sh",
        "application/xhtml+xml",
    }
)

COMPRESSED_SUFFIXES = frozenset(
    {
        ".gz",
        ".gzip",
        ".bz2",
        ".xz",
        ".zst",
        ".zip",
        ".7z",
        ".rar",
        ".tar",
        ".tgz",
        ".tbz2",
        ".txz",
        ".br",
    }
)

_BINARY_MAGIC_PREFIXES = (
    b"\x1f\x8b",  # gzip
    b"PK\x03\x04",  # zip / xlsx / docx
    b"PK\x05\x06",  # empty zip
    b"BZh",  # bzip2
    b"\xfd7zXZ\x00",  # xz
    b"%PDF-",  # pdf
    b"\x89PNG\r\n\x1a\n",  # png
    b"\xff\xd8\xff",  # jpeg
)


def _should_inline_text(mime: str, path: Path) -> bool:
    suffix = path.suffix.lower()
    if suffix in COMPRESSED_SUFFIXES:
        return False
    if mime.startswith("text/") or mime in TEXT_APPLICATION_MIMES:
        return True
    if mime == "application/octet-stream" and suffix in TEXT_ATTACHMENT_SUFFIXES:
        return True
    return False


def _extract_charset(mime_type: str | None) -> str | None:
    if not mime_type or ";" not in mime_type:
        return None
    for param in mime_type.split(";")[1:]:
        key, sep, value = param.partition("=")
        if not sep or key.strip().lower() != "charset":
            continue
        charset = value.strip().strip('"').strip("'").strip()
        if not charset:
            return None
        try:
            normalized = codecs.lookup(charset).name
        except LookupError:
            return None
        return "utf-8-sig" if normalized == "utf-8" else normalized
    return None


def _decode_strict(chunk: bytes, encoding: str, *, final: bool) -> str | None:
    try:
        decoder = codecs.getincrementaldecoder(encoding)("strict")
    except LookupError:
        return None
    try:
        return decoder.decode(chunk, final=final)
    except UnicodeDecodeError:
        return None


def _decode_text_preview(
    raw: bytes,
    *,
    truncated: bool,
    preferred_charset: str | None = None,
) -> str | None:
    chunk = raw[:65536]
    if not chunk:
        return ""
    if b"\x00" in chunk or chunk.startswith(_BINARY_MAGIC_PREFIXES):
        return None
    final = not truncated

    # Explicit charset parameter in MIME type (e.g. text/csv; charset=gb18030 or charset=utf-8).
    if preferred_charset:
        return _decode_strict(chunk, preferred_charset, final=final)

    # UTF-8 BOM is an explicit, unambiguous encoding signal.
    if chunk.startswith(b"\xef\xbb\xbf"):
        return _decode_strict(chunk, "utf-8-sig", final=final)

    # Without an encoding signal, decode strictly under both UTF-8 and GB18030.
    # Only inline when unambiguous (single valid decoding, or identical text such as ASCII).
    # When both succeed with different text (e.g. GB18030 "陆,200" vs UTF-8 "½,200"),
    # return None so Hermes receives the file metadata + path and inspects the raw file.
    utf8_text = _decode_strict(chunk, "utf-8-sig", final=final)
    gb_text = _decode_strict(chunk, "gb18030", final=final)
    if utf8_text is not None and gb_text is not None:
        return utf8_text if utf8_text == gb_text else None
    return utf8_text if utf8_text is not None else gb_text


def select_proactive_context(
    proactive_context: list[dict[str, Any]] | None,
    *,
    per_item_limit: int = 4000,
    total_limit: int = 8000,
) -> tuple[list[str], list[int]]:
    blocks: list[str] = []
    included_ids: list[int] = []
    remaining = total_limit
    for item in proactive_context or []:
        content = str(item.get("content_md") or "").strip()
        if not content or remaining <= 0:
            continue
        cap = min(per_item_limit, remaining)
        if len(content) > cap:
            content = content[:cap] + "…（内容已截断）"
        remaining -= len(content)
        ts = str(item.get("created_at") or "").strip()
        header = f"[系统主动推送，非用户发言 | {ts}]" if ts else "[系统主动推送，非用户发言]"
        blocks.append(f"{header}\n{content}")
        if item.get("id") is not None:
            included_ids.append(int(item["id"]))
    return blocks, included_ids


def context_text(text, quote, proactive_context, goal_index):
    parts: list[str] = []
    proactive_blocks, _ = select_proactive_context(proactive_context)
    if proactive_blocks:
        parts.append("\n\n".join(proactive_blocks))
    if goal_index and goal_index.strip():
        parts.append(goal_index.strip())
    if quote:
        q_text = quote.get("content_md") or quote.get("summary") or quote.get("text") or ""
        if quote.get("goal_id") is not None:
            goal_id = quote.get("goal_id")
            title = str(quote.get("title") or "").strip()
            label = f"引用目标上下文: #{goal_id}" + (f" {title}" if title else "")
            block = f"[{label}]"
        else:
            q = quote.get("title") or quote.get("message_id") or quote.get("feed_item_id") or ""
            block = f"[引用的上下文: {q}]"
        if q_text:
            block += f"\n{q_text}"
        parts.append(block)
    if text:
        parts.append(text)
    return "\n\n".join(parts)
