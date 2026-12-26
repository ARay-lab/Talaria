from __future__ import annotations

from contextlib import asynccontextmanager

from fastapi import FastAPI

from talaria_server.api import events as events_api
from talaria_server.api import ws as ws_api
from talaria_server.config import Settings
from talaria_server.db import Database, Repository
from talaria_server.events import EventBus


def create_app(settings: Settings | None = None) -> FastAPI:
    settings = settings or Settings.from_env()

    @asynccontextmanager
    async def lifespan(app: FastAPI):
        db = Database(settings.database_path)
        await db.connect()
        repo = Repository(db)
        bus = EventBus()
        app.state.settings = settings
        app.state.db = db
        app.state.repo = repo
        app.state.bus = bus
        app.state.events = bus
        try:
            yield
        finally:
            await db.close()

    app = FastAPI(title="Talaria Server", version="0.2.0", lifespan=lifespan)
    app.state.settings = settings
    app.include_router(events_api.router)
    app.include_router(ws_api.router)

    @app.get("/health")
    async def health() -> dict:
        return {"status": "ok", "service": "talaria-server"}

    return app


app = create_app()
