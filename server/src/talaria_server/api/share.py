from __future__ import annotations

from fastapi import APIRouter, BackgroundTasks, Depends, HTTPException, Request
from fastapi.responses import JSONResponse

from talaria_server.schemas import ShareRequest
from talaria_server.services import AttachmentNotFound, NotFound

from .deps import require_auth

router = APIRouter()


@router.post("/api/v1/share", status_code=202, dependencies=[Depends(require_auth)])
async def share(payload: ShareRequest, request: Request, background: BackgroundTasks):
    services = request.app.state.services
    try:
        attachments = await services.chat.resolve_attachments(payload.attachment_ids)
    except AttachmentNotFound as exc:
        raise HTTPException(status_code=422, detail=f"Unknown attachment: {exc}") from exc

    try:
        result = await services.share(payload.model_dump(), attachments)
    except NotFound as exc:
        raise HTTPException(status_code=404, detail=str(exc)) from exc

    if result["target"] == "chat":
        message = result["message"]
        segment = result["segment"]

        async def run_background():
            async for _ in services.chat.run_turn(
                message, segment, attachments=attachments
            ):
                pass

        background.add_task(run_background)
        result = {"target": "chat", "message": message}

    return JSONResponse(status_code=202, content=result)
