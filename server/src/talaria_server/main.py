from __future__ import annotations

import asyncio
import hmac
import json
import logging
from contextlib import asynccontextmanager, suppress

from fastapi import FastAPI
from starlette.responses import JSONResponse

from talaria_server import __version__
from talaria_server.api import assistant
from talaria_server.api import management
from talaria_server.api import attachments as attachments_api
from talaria_server.api import events as events_api
from talaria_server.api import feed as feed_api
from talaria_server.api import goals as goals_api
from talaria_server.api import interactions as interactions_api
from talaria_server.api import messages as messages_api
from talaria_server.api import profile as profile_api
from talaria_server.api import resources as resources_api
from talaria_server.resources import ResourceLibrary
from talaria_server.api import share as share_api
from talaria_server.api import wakeup as wakeup_api
from talaria_server.api import ws as ws_api
from talaria_server.compression import JsonCompression
from talaria_server.config import Settings
from talaria_server.db import Database, Repository
from talaria_server.events import EventBus
from talaria_server.mcp import create_mcp_server
from talaria_server.services import Services
from talaria_server.turns import Conflict

logger = logging.getLogger("talaria.main")


class McpBearerMiddleware:
    """Pure ASGI auth guard for the MCP Streamable HTTP endpoint."""

    def __init__(self, app, token: str, services_ref: dict[str, Services]):
        self.services_ref = services_ref
        self.app = app
        self.token = token

    async def __call__(self, scope, receive, send):
        if scope.get("type") == "http":
            headers = {k.lower(): v for k, v in scope.get("headers", [])}
            auth = headers.get(b"authorization", b"").decode("latin-1")
            provided = auth[7:].strip() if auth.lower().startswith("bearer ") else ""
            if not provided or not any(
                hmac.compare_digest(provided.encode(), token.encode())
                for token in (self.token, self.services_ref["services"].settings.runtime_token)
            ):
                response = JSONResponse(
                    status_code=401,
                    content={"detail": "Invalid or missing bearer token"},
                    headers={"WWW-Authenticate": "Bearer"},
                )
                await response(scope, receive, send)
                return
            services = self.services_ref["services"]
            services.observe_mcp(scope.get("method", ""))
            marker = headers.get(b"x-talaria-probe", b"").decode("latin-1")
            if marker and scope.get("method") == "POST":
                # Stateless JSON MCP. Only a nonempty tools/list result counts.
                body = bytearray()

                async def observe(message):
                    if message["type"] == "http.response.body" and len(body) <= 2**20:
                        body.extend(message.get("body", b""))
                        if not message.get("more_body") and len(body) <= 2**20:
                            with suppress(ValueError, AttributeError, RecursionError):
                                tools = json.loads(body).get("result", {}).get("tools")
                                if isinstance(tools, list) and any(
                                    isinstance(tool, dict) and tool.get("name") == "talaria_send_message"
                                    for tool in tools
                                ):
                                    services.acp_runtime.observe_tools(marker)
                    await send(message)

                return await self.app(scope, receive, observe)
        await self.app(scope, receive, send)


def create_app(settings: Settings | None = None) -> FastAPI:
    settings = settings or Settings.from_env()
    services_ref: dict[str, Services] = {}

    mcp = create_mcp_server(services_ref)
    mcp_asgi = mcp.streamable_http_app(
        streamable_http_path="/mcp",
        stateless_http=True,
        json_response=True,
        host="0.0.0.0",
    )

    @asynccontextmanager
    async def lifespan(app: FastAPI):
        db = Database(settings.database_path)
        await db.connect()
        repo = Repository(db)
        bus = EventBus()
        services = Services(settings, repo, bus)
        await services.chat.recover_pending()
        await services.feed_autonomy.recover_stale_runs()
        await repo.ensure_profile(
            settings.assistant_name, settings.assistant_avatar_url
        )
        services_ref["services"] = services
        app.state.settings = settings
        app.state.db = db
        app.state.repo = repo
        app.state.bus = bus
        app.state.events = bus
        app.state.services = services
        app.state.wakeup = services.wakeup
        app.state.feed_autonomy = services.feed_autonomy
        app.state.mcp = mcp
        if settings.wakeup_scheduler_enabled:
            services.wakeup.start_scheduler()
        if settings.feed_autonomy_scheduler_enabled:
            services.feed_autonomy.start_scheduler()
        services.start_health_monitor()
        if settings.acp_warmup_enabled:
            services.start_acp_warmup()

        mcp_started = asyncio.Event()
        mcp_stop = asyncio.Event()
        mcp_errors: list[BaseException] = []

        async def run_mcp_lifespan() -> None:
            try:
                async with mcp_asgi.router.lifespan_context(mcp_asgi):
                    mcp_started.set()
                    await mcp_stop.wait()
            except BaseException as exc:  # noqa: BLE001
                if not mcp_started.is_set():
                    mcp_errors.append(exc)
                    mcp_started.set()
                else:
                    logger.error("MCP session manager crashed")

        mcp_task = asyncio.create_task(run_mcp_lifespan())
        await mcp_started.wait()
        if mcp_errors:
            mcp_stop.set()
            with suppress(Exception):
                await mcp_task
            await services.close()
            await db.close()
            raise mcp_errors[0]

        app.state.thumbnail_slots = asyncio.Semaphore(2)
        app.state.resources = services.resources = ResourceLibrary(db, settings.attachments_dir, services.emit)
        await management.prepare(services)
        collector = asyncio.create_task(management.poll(services))
        indexer = asyncio.create_task(app.state.resources.run())
        try:
            yield
        finally:
            collector.cancel()
            await asyncio.gather(collector, return_exceptions=True)
            indexer.cancel()
            await asyncio.gather(indexer, return_exceptions=True)
            mcp_stop.set()
            with suppress(Exception):
                await mcp_task
            await services.close()
            await db.close()

    app = FastAPI(title="Talaria Server", version=__version__, lifespan=lifespan)
    app.state.settings = settings
    app.add_middleware(JsonCompression)
    # Bind authentication to the matched route, including behind a URL prefix.
    for route in mcp_asgi.routes:
        route.app = McpBearerMiddleware(route.app, settings.mcp_token or settings.talaria_token, services_ref)
        app.router.routes.append(route)

    for router in (
        messages_api.router,
        interactions_api.router,
        attachments_api.router,
        resources_api.router,
        share_api.router,
        feed_api.router,
        goals_api.router,
        profile_api.router,
        assistant.router,
        wakeup_api.router,
        events_api.router,
        ws_api.router,
    ):
        app.include_router(router)

    @app.exception_handler(Conflict)
    async def conflict(request, exc):
        return JSONResponse({"detail": str(exc)}, status_code=409)

    @app.get("/health")
    async def health() -> dict:
        return {"status": "ok", "service": "talaria-server"}

    return app


app = create_app()
