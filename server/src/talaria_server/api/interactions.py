from __future__ import annotations

from fastapi import APIRouter, Depends, HTTPException, Request

from talaria_server.schemas import InteractionCreate

from .deps import require_auth

router = APIRouter()


@router.post("/api/v1/interactions", status_code=201, dependencies=[Depends(require_auth)])
async def create_interaction(payload: InteractionCreate, request: Request):
    repo = request.app.state.repo
    if payload.message_id is not None and await repo.get_message(payload.message_id) is None:
        raise HTTPException(status_code=404, detail="Message not found")
    if payload.feed_item_id is not None and await repo.get_feed_item(payload.feed_item_id) is None:
        raise HTTPException(status_code=404, detail="Feed item not found")
    return await request.app.state.services.record_interaction(
        payload.model_dump(exclude_none=True)
    )
