from __future__ import annotations

from fastapi import APIRouter, Depends, Query, Request

from .deps import require_auth

router = APIRouter()


@router.get("/api/v1/events")
async def list_events(
    request: Request,
    since: int = Query(default=0, ge=0),
    limit: int = Query(default=500, ge=1, le=5000),
    _: str = Depends(require_auth),
) -> dict:
    repo = request.app.state.repo
    events = await repo.list_events(since=since, limit=limit)
    return {
        "events": [event.as_dict() for event in events],
        "latest_event_id": await repo.latest_event_id(),
    }
