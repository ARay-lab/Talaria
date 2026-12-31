"""Gzip bounded JSON responses only. Never intercept event or file streams."""
from __future__ import annotations

import asyncio
import gzip

from starlette.datastructures import Headers, MutableHeaders
from starlette.types import ASGIApp, Message, Receive, Scope, Send


def _accepts_gzip(value: str) -> bool:
    for item in value.lower().split(","):
        coding, _, params = item.strip().partition(";")
        if coding.strip() == "gzip":
            try:
                return 0 < float(params.strip().removeprefix("q=") or "1") <= 1
            except ValueError:
                return False
    return False


class JsonCompression:
    def __init__(self, app: ASGIApp):
        self.app = app

    async def __call__(self, scope: Scope, receive: Receive, send: Send):
        if scope["type"] != "http" or scope["method"] == "HEAD":
            return await self.app(scope, receive, send)
        compress = _accepts_gzip(Headers(scope=scope).get("accept-encoding", ""))
        start = None

        async def output(message: Message):
            nonlocal start
            if message["type"] == "http.response.start":
                headers = MutableHeaders(scope=message)
                if (headers.get("content-type", "").partition(";")[0] == "application/json"
                        and message["status"] in (200, 201, 202)
                        and "content-disposition" not in headers
                        and "content-encoding" not in headers
                        and int(headers.get("content-length", "0")) >= 1024):
                    headers.add_vary_header("Accept-Encoding")
                    if compress:
                        start = message
                        return
            elif start is not None:
                if message["type"] == "http.response.body" and not message.get("more_body"):
                    body = message.get("body", b"")
                    encoded = await asyncio.to_thread(gzip.compress, body, compresslevel=4)
                    if len(encoded) < len(body):
                        headers = MutableHeaders(scope=start)
                        headers["content-encoding"] = "gzip"
                        headers["content-length"] = str(len(encoded))
                        message = {**message, "body": encoded}
                await send(start)
                start = None
            await send(message)

        await self.app(scope, receive, output)
