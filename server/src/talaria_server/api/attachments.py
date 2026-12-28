from __future__ import annotations

from fastapi import APIRouter, Depends, File, HTTPException, Request, UploadFile
from fastapi.responses import FileResponse

from .deps import require_auth

router = APIRouter()


@router.post("/api/v1/attachments", status_code=201, dependencies=[Depends(require_auth)])
async def upload_attachment(request: Request, file: UploadFile = File(...)):
    services = request.app.state.services
    limit = services.settings.max_attachment_bytes
    data = await file.read(limit + 1)
    if len(data) > limit:
        limit_mb = limit / (1024 * 1024)
        label = f"{limit_mb:g} MB" if limit >= 1024 * 1024 else f"{limit} B"
        raise HTTPException(status_code=413, detail=f"附件超过大小限制（最大 {label}）")
    if not data:
        raise HTTPException(status_code=422, detail="Attachment is empty")
    return await services.save_attachment(
        filename=file.filename or "file",
        mime_type=file.content_type,
        data=data,
    )


@router.get("/api/v1/attachments/{attachment_id}", dependencies=[Depends(require_auth)])
async def download_attachment(attachment_id: str, request: Request):
    services = request.app.state.services
    try:
        item = await services.get_attachment(attachment_id)
    except Exception as exc:
        from talaria_server.services import NotFound

        if isinstance(exc, NotFound):
            raise HTTPException(status_code=404, detail="Attachment not found") from exc
        raise
    from pathlib import Path

    path = Path(item["path"])
    if not path.is_file():
        raise HTTPException(status_code=404, detail="Attachment file missing")
    return FileResponse(
        path,
        media_type=item["mime_type"],
        filename=item["filename"],
    )
