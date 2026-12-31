from __future__ import annotations

from fastapi import APIRouter, Depends, File, HTTPException, Request, UploadFile

from talaria_server.schemas import ProfilePatch

from .deps import require_auth

router = APIRouter()


@router.get("/api/v1/profile", dependencies=[Depends(require_auth)])
async def get_profile(request: Request):
    return await request.app.state.services.profile_payload()


@router.patch("/api/v1/profile", dependencies=[Depends(require_auth)])
async def patch_profile(payload: ProfilePatch, request: Request):
    services = request.app.state.services
    changes: dict = {}
    avatar_provided = False
    if payload.assistant is not None:
        fields = payload.assistant.model_fields_set
        if "name" in fields:
            raw_name = payload.assistant.name
            stripped = raw_name.strip() if isinstance(raw_name, str) else ""
            changes["name"] = stripped or services.settings.assistant_name or "Hermes"
        if "avatar_url" in fields:
            raw_avatar = payload.assistant.avatar_url
            changes["avatar_url"] = (
                raw_avatar.strip() if isinstance(raw_avatar, str) and raw_avatar.strip() else None
            )
            avatar_provided = True
    if payload.theme is not None and payload.theme.mode is not None:
        changes["theme_mode"] = payload.theme.mode
    if changes or avatar_provided:
        updated = await services.repo.update_profile(
            avatar_provided=avatar_provided, **changes
        )
        await services.emit("profile.updated", updated)
    return await services.profile_payload()


@router.post("/api/v1/profile/avatar", dependencies=[Depends(require_auth)])
async def upload_profile_avatar(request: Request, file: UploadFile = File(...)):
    services = request.app.state.services
    limit = min(services.settings.max_attachment_bytes, 5 * 1024 * 1024)
    data = await file.read(limit + 1)
    if len(data) > limit:
        limit_mb = limit / (1024 * 1024)
        label = f"{limit_mb:g} MB" if limit >= 1024 * 1024 else f"{limit} B"
        raise HTTPException(status_code=413, detail=f"头像超过大小限制（最大 {label}）")
    if not data:
        raise HTTPException(status_code=422, detail="Avatar is empty")
    try:
        return await services.upload_profile_avatar(
            filename=file.filename or "avatar.png",
            mime_type=file.content_type,
            data=data,
        )
    except ValueError as exc:
        raise HTTPException(status_code=422, detail=str(exc)) from exc


@router.post("/api/v1/acp/probe", dependencies=[Depends(require_auth)])
async def probe_acp(request: Request, rebind: bool = False):
    """Attach to the active ACP segment without submitting a prompt."""
    return await request.app.state.services.probe_acp(rebind=rebind)
