from __future__ import annotations

from fastapi import APIRouter, Depends, HTTPException, Path, Query, Request
from fastapi.responses import JSONResponse

from talaria_server.schemas import (
    FeedAutonomyPatch,
    FeedCreate,
    FeedFeedback,
    FeedPatch,
    FeedReadBatch,
)
from talaria_server.services import FeedAttachmentNotFound, NotFound, StaleFeedbackConflict

from .deps import require_auth

router = APIRouter()
SQLITE_MAX_INT = 9223372036854775807


@router.get("/api/v1/feed", dependencies=[Depends(require_auth)])
async def list_feed(
    request: Request,
    include_archived: bool = Query(default=False),
    include_disliked: bool = Query(default=False),
):
    repo = request.app.state.repo
    items = await repo.list_feed(
        include_archived=include_archived,
        include_disliked=include_disliked,
    )
    return {"items": items, "unread_count": await repo.unread_feed_count()}


@router.post("/api/v1/feed", status_code=201, dependencies=[Depends(require_auth)])
async def create_feed(payload: FeedCreate, request: Request):
    services = request.app.state.services
    try:
        item, _ = await services.publish_feed(
            title=payload.title,
            summary=payload.summary,
            content_md=payload.content_md,
            openui_dsl=payload.openui_dsl,
            media=payload.media,
            attachment_ids=payload.attachment_ids,
            source_tag=payload.source_tag,
            priority=payload.priority,
            topic=payload.topic,
            notify_level=payload.notify_level,
            source_urls=payload.source_urls,
        )
    except FeedAttachmentNotFound as exc:
        raise HTTPException(status_code=422, detail=f"Unknown attachment: {exc}") from exc
    except ValueError as exc:
        raise HTTPException(status_code=422, detail=str(exc)) from exc
    return item


@router.get("/api/v1/feed/feedback/by-topic", dependencies=[Depends(require_auth)])
async def feed_feedback_by_topic(request: Request):
    services = request.app.state.services
    by_topic = await services.feedback_by_topic()
    return {"by_topic": by_topic, "count": len(by_topic)}


@router.get("/api/v1/feed/autonomy", dependencies=[Depends(require_auth)])
async def get_feed_autonomy(request: Request):
    services = request.app.state.services
    return await services.feed_autonomy.autonomy_payload()


@router.patch("/api/v1/feed/autonomy", dependencies=[Depends(require_auth)])
async def patch_feed_autonomy(payload: FeedAutonomyPatch, request: Request):
    services = request.app.state.services
    await services.feed_autonomy.set_enabled(payload.enabled)
    return await services.feed_autonomy.autonomy_payload()


@router.delete("/api/v1/feed/preferences", dependencies=[Depends(require_auth)])
async def clear_feed_preferences(request: Request):
    services = request.app.state.services
    return await services.feed_autonomy.clear_preferences()


@router.post("/api/v1/feed/read-batch", dependencies=[Depends(require_auth)])
async def mark_feed_read_batch(payload: FeedReadBatch, request: Request):
    services = request.app.state.services
    return await services.mark_feed_read_batch(payload.item_ids)


@router.post("/api/v1/feed/read-all", dependencies=[Depends(require_auth)])
async def mark_all_feed_read(request: Request):
    services = request.app.state.services
    return await services.mark_all_feed_read()


@router.patch("/api/v1/feed/{item_id}", dependencies=[Depends(require_auth)])
async def patch_feed(
    payload: FeedPatch,
    request: Request,
    item_id: int = Path(ge=1, le=SQLITE_MAX_INT),
):
    services = request.app.state.services
    raw_changes = payload.model_dump(exclude_unset=True)
    expected_feedback_rev = raw_changes.pop("expected_feedback_rev", None)
    client_id = raw_changes.pop("client_id", None)
    client_seq = raw_changes.pop("client_seq", None)
    changes = {k: v for k, v in raw_changes.items() if k == "feedback" or v is not None}
    try:
        item, _ = await services.update_feed(
            item_id,
            changes,
            expected_feedback_rev=expected_feedback_rev,
            client_id=client_id,
            client_seq=client_seq,
        )
    except NotFound as exc:
        raise HTTPException(status_code=404, detail="Feed item not found") from exc
    except StaleFeedbackConflict as exc:
        return JSONResponse(
            status_code=409,
            content={
                "detail": str(exc),
                "code": "stale_feedback",
                "feed_item": exc.item,
            },
        )
    return item


@router.post("/api/v1/feed/{item_id}/feedback", dependencies=[Depends(require_auth)])
async def set_feed_feedback(
    payload: FeedFeedback,
    request: Request,
    item_id: int = Path(ge=1, le=SQLITE_MAX_INT),
):
    services = request.app.state.services
    try:
        item, _ = await services.set_feed_feedback(
            item_id,
            payload.feedback,
            expected_feedback_rev=payload.expected_feedback_rev,
            client_id=payload.client_id,
            client_seq=payload.client_seq,
        )
    except NotFound as exc:
        raise HTTPException(status_code=404, detail="Feed item not found") from exc
    except StaleFeedbackConflict as exc:
        return JSONResponse(
            status_code=409,
            content={
                "detail": str(exc),
                "code": "stale_feedback",
                "feed_item": exc.item,
            },
        )
    return item


@router.post("/api/v1/feed/{item_id}/read", dependencies=[Depends(require_auth)])
async def mark_feed_read(
    request: Request,
    item_id: int = Path(ge=1, le=SQLITE_MAX_INT),
):
    services = request.app.state.services
    try:
        item, _ = await services.update_feed(item_id, {"is_read": True})
    except NotFound as exc:
        raise HTTPException(status_code=404, detail="Feed item not found") from exc
    return item
