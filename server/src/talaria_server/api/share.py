from __future__ import annotations

from fastapi import APIRouter, Depends, HTTPException, Request
from fastapi.responses import JSONResponse

from talaria_server.schemas import ShareRequest
from talaria_server.services import NotFound
from talaria_server.turns import AttachmentNotFound

from .deps import require_auth

router = APIRouter()


@router.post("/api/v1/share", status_code=202, dependencies=[Depends(require_auth)])
async def share(payload: ShareRequest, request: Request):
    services = request.app.state.services
    try:
        attachments = await services.chat.resolve_attachments(payload.attachment_ids)
    except AttachmentNotFound as exc:
        raise HTTPException(status_code=422, detail=f"Unknown attachment: {exc}") from exc

    try:
        result = await services.share(payload.model_dump(), attachments)
    except NotFound as exc:
        raise HTTPException(status_code=404, detail=str(exc)) from exc

    return JSONResponse(status_code=202, content=result)


@router.get("/api/v1/spaces/inbox", dependencies=[Depends(require_auth)])
async def inbox(request: Request):
    repo = request.app.state.repo
    space = await repo.db.fetchone("SELECT id FROM spaces WHERE name=?", ("收件箱",))
    return {"entries": await repo.get_space_kv(space["id"], "inbox", []) if space else []}
