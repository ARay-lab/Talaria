"""Extract inline ``MEDIA:`` markers and safe remote images for Talaria.

The module intentionally centralises all network facing validation so that both
chat/proactive messages and autonomous Feed generation share the same SSRF,
timeout, content-type and size protections.
"""

from __future__ import annotations

import asyncio
import ipaddress
import logging
import mimetypes
import re
import tempfile
from dataclasses import dataclass, field
from html.parser import HTMLParser
from pathlib import Path
from typing import Any, BinaryIO
from urllib.parse import urljoin, urlsplit

import httpx

logger = logging.getLogger("talaria.media")

ALLOWED_IMAGE_MIMES: dict[str, str] = {
    "image/png": "png",
    "image/jpeg": "jpg",
    "image/jpg": "jpg",
    "image/webp": "webp",
    "image/gif": "gif",
}
HTML_MIMES = {"text/html", "application/xhtml+xml"}
MIN_DISCOVERED_IMAGE_BYTES = 5 * 1024
MAX_DISCOVERED_IMAGES = 3
MAX_IMAGE_ATTEMPTS = 12
PAGE_FETCH_MAX_BYTES = 2 * 1024 * 1024

_MEDIA_MARKER_RE = re.compile(r"MEDIA:")
_INLINE_CODE_RE = re.compile(r"(`+)(.*?)\1")
_FENCE_RE = re.compile(r"^(`{3,}|~{3,})")
_URL_RE = re.compile(r"https?://[^\s)\]>\"']+")
_TRAILING_URL_PUNCT = ".,;:!?，。；：！？"
_INLINE_TRAILING_PUNCT = ",;:!?，。；：！？）】」》])}>'\""
_SMALL_ASSET_TOKENS = (
    "favicon",
    "sprite",
    "1x1",
    "pixel",
    "spacer",
    "tracking",
    "tracker",
    "logo",
    "icon",
)


@dataclass(slots=True)
class MediaMarker:
    start: int
    end: int
    target: str


@dataclass(slots=True)
class MediaExtractionResult:
    content_md: str
    attachments: list[dict[str, Any]] = field(default_factory=list)
    removed: int = 0

    @property
    def has_image(self) -> bool:
        return any(str(item.get("kind") or "").startswith("image") for item in self.attachments)


class _ImageMetaParser(HTMLParser):
    def __init__(self) -> None:
        super().__init__(convert_charrefs=True)
        self.og_images: list[str] = []
        self.twitter_images: list[str] = []
        self.link_images: list[str] = []
        self.img_sources: list[str] = []

    def handle_starttag(self, tag: str, attrs: list[tuple[str, str | None]]) -> None:
        attributes = {key.lower(): (value or "").strip() for key, value in attrs}
        if tag == "meta":
            key = (
                attributes.get("property")
                or attributes.get("name")
                or attributes.get("itemprop")
                or ""
            ).lower()
            content = attributes.get("content", "")
            if not content:
                return
            if key in {"og:image", "og:image:url", "og:image:secure_url"}:
                self.og_images.append(content)
            elif key in {"twitter:image", "twitter:image:src"}:
                self.twitter_images.append(content)
        elif tag == "link":
            rel = attributes.get("rel", "").lower().split()
            href = attributes.get("href", "")
            if href and ("image_src" in rel or "preload" in rel and "image" in rel):
                self.link_images.append(href)
        elif tag == "img":
            src = attributes.get("src", "")
            if src:
                self.img_sources.append(src)


def _offset_of_rest_start(line: str, after: int) -> int:
    index = after
    while index < len(line) and line[index].isspace():
        index += 1
    return index


def find_media_markers(text: str) -> list[MediaMarker]:
    """Return all active ``MEDIA:`` markers outside code fences/inline code."""
    if not text or "MEDIA:" not in text:
        return []
    markers: list[MediaMarker] = []
    in_fence = False
    fence_char = ""
    fence_len = 0
    line_offset = 0
    for raw_line in text.splitlines(keepends=True):
        line_no_nl = raw_line.rstrip("\r\n")
        stripped = line_no_nl.lstrip()
        fence_match = _FENCE_RE.match(stripped)
        if fence_match:
            token = fence_match.group(1)
            if not in_fence:
                in_fence = True
                fence_char = token[0]
                fence_len = len(token)
                line_offset += len(raw_line)
                continue
            if (
                token[0] == fence_char
                and len(token) >= fence_len
                and not stripped[len(token) :].strip()
            ):
                in_fence = False
                fence_char = ""
                fence_len = 0
                line_offset += len(raw_line)
                continue
        if in_fence:
            line_offset += len(raw_line)
            continue

        masked = list(line_no_nl)
        for match in _INLINE_CODE_RE.finditer(line_no_nl):
            for idx in range(match.start(), match.end()):
                masked[idx] = " "
        masked_line = "".join(masked)
        matches = list(_MEDIA_MARKER_RE.finditer(masked_line))
        if not matches:
            line_offset += len(raw_line)
            continue

        # A standalone line may contain spaces in the local path; treat the
        # whole remainder of the line as the target in that case.
        standalone = (
            len(matches) == 1
            and matches[0].start() == len(line_no_nl) - len(stripped)
        )
        for match in matches:
            after = match.end()
            if standalone:
                rest_start = _offset_of_rest_start(line_no_nl, after)
                if rest_start >= len(line_no_nl):
                    continue
                end = len(line_no_nl)
                while end > rest_start and line_no_nl[end - 1].isspace():
                    end -= 1
                raw_target = line_no_nl[rest_start:end]
                target = raw_target.strip().strip("`'\"")
                if not target:
                    continue
                markers.append(
                    MediaMarker(line_offset + match.start(), line_offset + end, target)
                )
                break
            # Inline marker: consume a single non-whitespace token.
            end = after
            while end < len(line_no_nl) and not line_no_nl[end].isspace():
                end += 1
            token_end = end
            while token_end > after and line_no_nl[token_end - 1] in _INLINE_TRAILING_PUNCT:
                token_end -= 1
            raw_target = line_no_nl[after:token_end]
            target = raw_target.strip("`'\"")
            if not target:
                continue
            markers.append(
                MediaMarker(line_offset + match.start(), line_offset + token_end, target)
            )
        line_offset += len(raw_line)
    return markers


def _tidy_after_removal(text: str) -> str:
    lines = [re.sub(r"[ \t]+$", "", line) for line in text.splitlines()]
    result = "\n".join(lines)
    result = re.sub(r"\n{3,}", "\n\n", result)
    return result.strip()


def remove_media_markers(text: str, markers: list[MediaMarker]) -> str:
    if not markers:
        return text
    result = text
    for marker in sorted(markers, key=lambda item: item.start, reverse=True):
        result = result[: marker.start] + result[marker.end :]
    return _tidy_after_removal(result)


def notification_body(
    content: str,
    attachments: list[dict[str, Any]] | None,
    *,
    fallback: str,
) -> str:
    cleaned = (content or "").strip()
    if cleaned:
        return cleaned[:160]
    attachments = attachments or []
    if attachments:
        has_image = any(
            str(item.get("kind") or "").startswith("image") or
            str(item.get("mime_type") or "").lower().startswith("image/")
            for item in attachments
        )
        return "[图片]" if has_image else "[附件]"
    return fallback


# --------------------------------------------------------------------- paths
def allowed_media_roots(settings: Any) -> list[Path]:
    candidates: list[Path] = []
    for attr in ("attachments_dir", "host_attachments_dir"):
        value = getattr(settings, attr, None)
        if value:
            candidates.append(Path(value))
    for value in getattr(settings, "media_roots", None) or []:
        if value:
            candidates.append(Path(value))
    roots: list[Path] = []
    for candidate in candidates:
        try:
            resolved = candidate.expanduser().resolve()
        except (OSError, RuntimeError):
            continue
        if resolved not in roots:
            roots.append(resolved)
    return roots


def _is_within(path: Path, root: Path) -> bool:
    try:
        path.relative_to(root)
        return True
    except ValueError:
        return False


async def _attachment_from_local_path(services: Any, raw_path: str) -> dict[str, Any] | None:
    if not raw_path or "\x00" in raw_path:
        return None
    try:
        candidate = Path(raw_path).expanduser()
        resolved = candidate.resolve()
    except (OSError, RuntimeError):
        return None
    if not any(_is_within(resolved, root) for root in allowed_media_roots(services.settings)):
        logger.info("MEDIA local path rejected outside allowed roots")
        return None
    try:
        if not resolved.is_file():
            return None
        stat = resolved.stat()
    except OSError:
        return None
    max_bytes = int(services.settings.max_attachment_bytes)
    if stat.st_size > max_bytes:
        logger.info("MEDIA local file rejected: too large")
        return None
    mime_type = mimetypes.guess_type(resolved.name)[0] or "application/octet-stream"
    try:
        with resolved.open("rb") as stream:
            return await services.save_attachment(resolved.name, mime_type, stream)
    except (OSError, ValueError):
        return None


# ------------------------------------------------------------------ network
def _is_public_ip(value: str) -> bool:
    try:
        address = ipaddress.ip_address(value)
    except ValueError:
        return False
    if isinstance(address, ipaddress.IPv6Address) and address.ipv4_mapped is not None:
        address = address.ipv4_mapped
    return address.is_global and not (
        address.is_private
        or address.is_loopback
        or address.is_link_local
        or address.is_reserved
        or address.is_multicast
        or address.is_unspecified
    )


def _forbidden_hostname(hostname: str) -> bool:
    host = hostname.lower().rstrip(".")
    return (
        host == "localhost"
        or host.endswith(".localhost")
        or host.endswith(".local")
        or host.endswith(".internal")
    )


async def _public_endpoint(url: httpx.URL, *, mock: bool) -> httpx.URL:
    # Use the same parsed authority for validation, Host and TLS.
    if url.scheme not in {"http", "https"} or not url.host or url.userinfo:
        raise ValueError("仅支持不含凭据的 http/https 链接")
    hostname = url.raw_host.decode("ascii")
    if _forbidden_hostname(hostname) or "%" in hostname:
        raise ValueError("拒绝访问本地或内网地址")
    try:
        literal = ipaddress.ip_address(hostname)
    except ValueError:
        if mock:
            return url
        try:
            infos = await asyncio.wait_for(
                asyncio.get_running_loop().getaddrinfo(
                    hostname, url.port or (443 if url.scheme == "https" else 80)
                ),
                timeout=3.0,
            )
        except (OSError, TimeoutError) as exc:
            raise ValueError("媒体地址解析失败") from exc
        addresses = [info[4][0] for info in infos]
    else:
        addresses = [str(literal)]
    if not addresses or not all(_is_public_ip(ip) for ip in addresses):
        raise ValueError("拒绝访问非公网地址")
    # A numeric endpoint prevents a second DNS lookup at connect time.
    return url.copy_with(host=addresses[0])


async def fetch_url_limited(
    services: Any,
    url: str,
    *,
    max_bytes: int,
    timeout: float | None = None,
    allowed_mimes: set[str] | None = None,
    min_bytes: int = 0,
    destination: BinaryIO | None = None,
) -> tuple[bytes, str, str]:
    if not bool(getattr(services.settings, "media_fetch_enabled", True)):
        raise ValueError("远程媒体抓取已关闭")
    timeout_value = float(
        timeout
        if timeout is not None
        else getattr(services.settings, "media_fetch_timeout_seconds", 6.0)
    )
    transport = getattr(services, "http_transport", None)
    current = url
    async with asyncio.timeout(timeout_value):
        for _ in range(4):
            original = httpx.URL(current)
            endpoint = await _public_endpoint(original, mock=isinstance(transport, httpx.MockTransport))
            # A separate pool per hop prevents reuse of a TLS session for a
            # different hostname sharing the same IP.
            async with httpx.AsyncClient(
                transport=transport, trust_env=False, timeout=timeout_value
            ) as client, client.stream(
                "GET", endpoint,
                headers={"Host": original.netloc.decode("ascii"), "Accept-Encoding": "identity"},
                extensions={"sni_hostname": original.raw_host.decode("ascii")},
            ) as response:
                if response.status_code in {301, 302, 303, 307, 308}:
                    location = response.headers.get("location")
                    if not location:
                        raise ValueError("重定向缺少地址")
                    current = urljoin(current, location)
                    continue
                if not response.is_success:
                    raise ValueError(f"HTTP {response.status_code}")
                content_type = response.headers.get("content-type", "").split(";")[0].strip().lower()
                if allowed_mimes is not None and content_type not in allowed_mimes:
                    raise ValueError("不支持的内容类型")
                if response.headers.get("content-encoding", "identity").lower() != "identity":
                    raise ValueError("不支持压缩响应")
                if int(response.headers.get("content-length") or 0) > max_bytes:
                    raise ValueError("响应体积超过上限")
                data = bytearray()
                received = 0
                async for chunk in response.aiter_bytes():
                    received += len(chunk)
                    if received > max_bytes:
                        raise ValueError("响应体积超过上限")
                    if destination is None:
                        data.extend(chunk)
                    else:
                        await asyncio.to_thread(destination.write, chunk)
                if received < min_bytes:
                    raise ValueError("响应内容过小")
                return bytes(data), content_type, current
    raise ValueError("重定向次数过多")


def _filename_for_image(url: str, mime_type: str, fallback_prefix: str = "image") -> str:
    path_name = Path(urlsplit(url).path).name
    suffix = ALLOWED_IMAGE_MIMES.get(mime_type, "png")
    if path_name:
        understood = Path(path_name).suffix.lower()
        if understood in {".png", ".jpg", ".jpeg", ".webp", ".gif"}:
            return path_name
        return f"{path_name}.{suffix}"
    return f"{fallback_prefix}.{suffix}"


async def _attachment_from_remote_url(services: Any, url: str, *, feed=False) -> dict[str, Any] | None:
    limit = services.settings.max_attachment_bytes
    if feed:
        limit = min(limit, 5 * 1024 * 1024)
    with tempfile.TemporaryFile() as stream:
        _, content_type, final_url = await fetch_url_limited(
            services, url, max_bytes=limit, allowed_mimes=set(ALLOWED_IMAGE_MIMES),
            destination=stream,
        )
        if not stream.tell():
            return None
        stream.seek(0)
        filename = _filename_for_image(final_url or url, content_type)
        return await services.save_attachment(filename, content_type, stream)


async def process_media_text(services: Any, text: str) -> MediaExtractionResult:
    """Resolve MEDIA markers and return cleaned Markdown plus attachments."""
    markers = find_media_markers(text)
    if not markers:
        return MediaExtractionResult(content_md=text)
    attachments: list[dict[str, Any]] = []
    successful: list[MediaMarker] = []
    cache: dict[str, dict[str, Any] | None] = {}
    seen_ids: set[str] = set()
    for marker in markers:
        target = marker.target.strip()
        cache_key = target
        if cache_key not in cache:
            attachment: dict[str, Any] | None = None
            try:
                lowered = target.lower()
                if lowered.startswith(("http://", "https://")):
                    attachment = await _attachment_from_remote_url(services, target)
                else:
                    attachment = await _attachment_from_local_path(services, target)
            except Exception as exc:  # noqa: BLE001 - never break message delivery
                logger.info("MEDIA marker rejected: %s", exc)
                attachment = None
            cache[cache_key] = attachment
        attachment = cache[cache_key]
        if attachment is None:
            continue
        successful.append(marker)
        attachment_id = str(attachment.get("id") or "")
        if attachment_id and attachment_id in seen_ids:
            continue
        if attachment_id:
            seen_ids.add(attachment_id)
        attachments.append(attachment)
    if not successful:
        return MediaExtractionResult(content_md=text)
    return MediaExtractionResult(
        content_md=remove_media_markers(text, successful),
        attachments=attachments,
        removed=len(successful),
    )


# Keep a descriptive public alias for callers/tests.
extract_media = process_media_text


# ------------------------------------------------------------ feed discovery
def extract_urls(text: str | None) -> list[str]:
    if not text:
        return []
    urls: list[str] = []
    for match in _URL_RE.findall(text):
        cleaned = match.rstrip(_TRAILING_URL_PUNCT)
        if cleaned and cleaned not in urls:
            urls.append(cleaned)
    return urls


def _resolve_candidate(candidate: str, base_url: str) -> str | None:
    value = candidate.strip()
    if not value:
        return None
    absolute = urljoin(base_url, value)
    parsed = urlsplit(absolute)
    if parsed.scheme.lower() not in {"http", "https"} or not parsed.hostname:
        return None
    return absolute


def extract_page_image_urls(html: str, base_url: str) -> list[str]:
    parser = _ImageMetaParser()
    try:
        parser.feed(html)
        parser.close()
    except Exception:  # noqa: BLE001 - malformed HTML should degrade gracefully
        pass
    ordered = [
        *parser.og_images,
        *parser.twitter_images,
        *parser.link_images,
        *parser.img_sources,
    ]
    result: list[str] = []
    for raw in ordered:
        resolved = _resolve_candidate(raw, base_url)
        if resolved and resolved not in result:
            result.append(resolved)
            if len(result) >= MAX_IMAGE_ATTEMPTS:
                break
    return result


def _looks_like_small_asset(url: str) -> bool:
    path = urlsplit(url).path.lower()
    name = Path(path).name
    return any(token in name for token in _SMALL_ASSET_TOKENS)


def _image_dimensions(data: bytes) -> tuple[int, int] | None:
    try:
        if data.startswith(b"\x89PNG\r\n\x1a\n") and len(data) >= 24:
            width = int.from_bytes(data[16:20], "big")
            height = int.from_bytes(data[20:24], "big")
            return width, height
        if data.startswith((b"GIF87a", b"GIF89a")) and len(data) >= 10:
            return (
                int.from_bytes(data[6:8], "little"),
                int.from_bytes(data[8:10], "little"),
            )
        if data.startswith(b"\xff\xd8"):
            index = 2
            while index + 9 < len(data):
                if data[index] != 0xFF:
                    index += 1
                    continue
                marker = data[index + 1]
                if marker in {0xD8, 0xD9}:
                    index += 2
                    continue
                if index + 4 > len(data):
                    break
                segment_length = int.from_bytes(data[index + 2 : index + 4], "big")
                if marker in {
                    0xC0,
                    0xC1,
                    0xC2,
                    0xC3,
                    0xC5,
                    0xC6,
                    0xC7,
                    0xC9,
                    0xCA,
                    0xCB,
                    0xCD,
                    0xCE,
                    0xCF,
                } and index + 9 <= len(data):
                    height = int.from_bytes(data[index + 5 : index + 7], "big")
                    width = int.from_bytes(data[index + 7 : index + 9], "big")
                    return width, height
                if segment_length <= 0:
                    break
                index += 2 + segment_length
        if data.startswith(b"RIFF") and data[8:12] == b"WEBP" and len(data) >= 30:
            chunk = data[12:16]
            if chunk == b"VP8X":
                width = 1 + int.from_bytes(data[24:27], "little")
                height = 1 + int.from_bytes(data[27:30], "little")
                return width, height
            if chunk == b"VP8 " and len(data) >= 30:
                width = int.from_bytes(data[26:28], "little") & 0x3FFF
                height = int.from_bytes(data[28:30], "little") & 0x3FFF
                return width, height
    except Exception:  # noqa: BLE001
        return None
    return None


def _is_decorative_or_tiny(url: str, data: bytes) -> bool:
    if _looks_like_small_asset(url):
        return True
    if len(data) < MIN_DISCOVERED_IMAGE_BYTES:
        return True
    dimensions = _image_dimensions(data)
    if dimensions is not None:
        width, height = dimensions
        if width < 80 or height < 80:
            return True
    return False


def feed_media_from_attachment(meta: dict[str, Any]) -> dict[str, Any]:
    return {
        "id": meta["id"],
        "url": f"/api/v1/attachments/{meta['id']}",
        "filename": meta["filename"],
        "mime_type": meta["mime_type"],
        "size": meta["size"],
        "kind": "image" if str(meta.get("mime_type") or "").startswith("image/") else meta.get("kind", "file"),
    }


async def localize_feed_media(services: Any, media: list[dict[str, Any]]) -> list[dict[str, Any]]:
    """Try to mirror explicit external media items into local attachments."""
    localized: list[dict[str, Any]] = []
    for item in media:
        url = str(item.get("url") or "")
        if not url.lower().startswith(("http://", "https://")):
            localized.append(dict(item))
            continue
        try:
            meta = await _attachment_from_remote_url(services, url, feed=True)
        except Exception as exc:  # noqa: BLE001 - keep safe original URL on failure
            logger.info("explicit feed media download skipped: %s", exc)
            meta = None
        if meta is None:
            localized.append(dict(item))
            continue
        converted = feed_media_from_attachment(meta)
        if item.get("alt"):
            converted["alt"] = item["alt"]
        localized.append(converted)
    return localized


async def discover_feed_media(
    services: Any,
    source_urls: list[str],
    *,
    max_images: int = MAX_DISCOVERED_IMAGES,
) -> list[dict[str, Any]]:
    """Fetch source pages and mirror up to ``max_images`` real images locally."""
    if max_images <= 0 or not source_urls:
        return []
    if not bool(getattr(services.settings, "media_fetch_enabled", True)):
        return []
    timeout = float(getattr(services.settings, "media_fetch_timeout_seconds", 6.0))
    max_bytes = min(5 * 1024 * 1024, int(services.settings.max_attachment_bytes))
    results: list[dict[str, Any]] = []
    seen_images: set[str] = set()
    seen_pages: set[str] = set()
    for page_url in source_urls[:5]:
        if len(results) >= max_images or len(seen_images) >= MAX_IMAGE_ATTEMPTS:
            break
        if page_url in seen_pages:
            continue
        seen_pages.add(page_url)
        try:
            page_bytes, _content_type, final_page = await fetch_url_limited(
                services,
                page_url,
                max_bytes=PAGE_FETCH_MAX_BYTES,
                timeout=timeout,
                allowed_mimes=HTML_MIMES | {""},
            )
            html = page_bytes.decode("utf-8", errors="replace")
            candidates = extract_page_image_urls(html, final_page)
        except Exception as exc:  # noqa: BLE001 - page fetch failure degrades gracefully
            logger.info("feed page image discovery failed: %s", exc)
            continue
        for image_url in candidates:
            if len(results) >= max_images or len(seen_images) >= MAX_IMAGE_ATTEMPTS:
                break
            if image_url in seen_images:
                continue
            seen_images.add(image_url)
            try:
                data, content_type, final_image = await fetch_url_limited(
                    services,
                    image_url,
                    max_bytes=max_bytes,
                    timeout=timeout,
                    allowed_mimes=set(ALLOWED_IMAGE_MIMES),
                    min_bytes=MIN_DISCOVERED_IMAGE_BYTES,
                )
                if _is_decorative_or_tiny(final_image or image_url, data):
                    continue
                filename = _filename_for_image(final_image or image_url, content_type, "cover")
                meta = await services.save_attachment(filename, content_type, data)
                results.append(feed_media_from_attachment(meta))
            except Exception as exc:  # noqa: BLE001 - skip bad image candidates
                logger.info("feed candidate image skipped: %s", exc)
                continue
    return results
