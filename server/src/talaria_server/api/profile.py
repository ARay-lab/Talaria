from __future__ import annotations

from fastapi import APIRouter, Depends, Request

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
        if "name" in fields and payload.assistant.name is not None:
            changes["name"] = payload.assistant.name
        if "avatar_url" in fields:
            changes["avatar_url"] = payload.assistant.avatar_url
            avatar_provided = True
    if payload.theme is not None and payload.theme.mode is not None:
        changes["theme_mode"] = payload.theme.mode
    if changes or avatar_provided:
        updated = await services.repo.update_profile(
            avatar_provided=avatar_provided, **changes
        )
        await services.emit("profile.updated", updated)
    return await services.profile_payload()
