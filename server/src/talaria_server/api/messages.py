from __future__ import annotations

from fastapi import APIRouter, Depends, HTTPException, Query, Request
from fastapi.responses import StreamingResponse

from talaria_server.schemas import CommandExec, MessageCreate
from talaria_server.services import AttachmentNotFound, sse_event

from .deps import require_auth

router = APIRouter()


@router.get("/api/v1/messages", dependencies=[Depends(require_auth)])
async def list_messages(
    request: Request,
    after_id: int | None = Query(default=None, ge=1),
    limit: int = Query(default=300, ge=1, le=1000),
):
    repo = request.app.state.repo
    messages = await repo.list_messages(after_id=after_id, limit=limit)
    return {
        "messages": messages,
        "latest_event_id": await repo.latest_event_id(),
    }


@router.post("/api/v1/messages", dependencies=[Depends(require_auth)])
async def send_message(payload: MessageCreate, request: Request):
    services = request.app.state.services
    try:
        attachments = await services.chat.resolve_attachments(payload.attachment_ids)
    except AttachmentNotFound as exc:
        raise HTTPException(status_code=422, detail=f"Unknown attachment: {exc}") from exc

    async def event_stream():
        async for event in services.chat.stream_new_message(
            payload.text,
            quote_ref=payload.quote_ref,
            attachments=attachments,
            source_type=payload.source_type,
        ):
            yield sse_event(event)

    return StreamingResponse(
        event_stream(),
        media_type="text/event-stream",
        headers={
            "Cache-Control": "no-cache",
            "Connection": "keep-alive",
            "X-Accel-Buffering": "no",
        },
    )


@router.post("/api/v1/messages/stop", dependencies=[Depends(require_auth)])
async def stop_message(request: Request):
    stopped = await request.app.state.services.chat.stop_active()
    return {"stopped": stopped}


@router.get("/api/v1/commands", dependencies=[Depends(require_auth)])
async def list_commands(request: Request):
    commands = await request.app.state.services.list_commands()
    return {"commands": commands}


@router.post("/api/v1/commands/exec", dependencies=[Depends(require_auth)])
async def execute_command(payload: CommandExec, request: Request):
    try:
        return await request.app.state.services.execute_command(payload.command)
    except Exception as exc:
        from talaria_server.hermes import HermesError

        if isinstance(exc, HermesError):
            raise HTTPException(status_code=502, detail=str(exc)) from exc
        raise
