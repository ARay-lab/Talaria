from __future__ import annotations

from fastapi import APIRouter, Depends, HTTPException, Query, Request

from talaria_server.schemas import FeedCreate, FeedPatch
from talaria_server.services import NotFound

from .deps import require_auth

router = APIRouter()


@router.get("/api/v1/feed", dependencies=[Depends(require_auth)])
async def list_feed(
    request: Request,
    include_archived: bool = Query(default=False),
):
    repo = request.app.state.repo
    items = await repo.list_feed(include_archived=include_archived)
    return {"items": items, "unread_count": await repo.unread_feed_count()}


@router.post("/api/v1/feed", status_code=201, dependencies=[Depends(require_auth)])
async def create_feed(payload: FeedCreate, request: Request):
    services = request.app.state.services
    item, _ = await services.publish_feed(
        title=payload.title,
        summary=payload.summary,
        content_md=payload.content_md,
        openui_dsl=payload.openui_dsl,
        media=payload.media,
        source_tag=payload.source_tag,
        priority=payload.priority,
        notify_level=payload.notify_level,
    )
    return item


@router.patch("/api/v1/feed/{item_id}", dependencies=[Depends(require_auth)])
async def patch_feed(item_id: int, payload: FeedPatch, request: Request):
    services = request.app.state.services
    changes = payload.model_dump(exclude_none=True)
    try:
        item, _ = await services.update_feed(item_id, changes)
    except NotFound as exc:
        raise HTTPException(status_code=404, detail="Feed item not found") from exc
    return item


@router.post("/api/v1/feed/{item_id}/read", dependencies=[Depends(require_auth)])
async def mark_feed_read(item_id: int, request: Request):
    services = request.app.state.services
    try:
        item, _ = await services.update_feed(item_id, {"is_read": True})
    except NotFound as exc:
        raise HTTPException(status_code=404, detail="Feed item not found") from exc
    return item
