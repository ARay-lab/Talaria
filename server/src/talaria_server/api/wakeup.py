from __future__ import annotations

from fastapi import APIRouter, Depends, HTTPException, Request

from talaria_server.schemas import WakeupConfigPatch, WakeupTriggerRequest
from talaria_server.wakeup import WakeupConflict

from .deps import require_auth

router = APIRouter()


@router.get("/api/v1/settings/wakeup", dependencies=[Depends(require_auth)])
async def get_wakeup_settings(request: Request):
    return await request.app.state.services.wakeup.get_payload()


@router.patch("/api/v1/settings/wakeup", dependencies=[Depends(require_auth)])
async def patch_wakeup_settings(payload: WakeupConfigPatch, request: Request):
    service = request.app.state.services.wakeup
    try:
        await service.update_config(payload.model_dump(exclude_unset=True))
    except ValueError as exc:
        raise HTTPException(status_code=422, detail=str(exc)) from exc
    return await service.get_payload()


@router.post("/api/v1/settings/wakeup/trigger", dependencies=[Depends(require_auth)])
async def trigger_wakeup(
    request: Request, payload: WakeupTriggerRequest | None = None
):
    service = request.app.state.services.wakeup
    body = payload or WakeupTriggerRequest()
    try:
        log = await service.check_and_wake(
            dry_run=body.dry_run,
            force=body.force,
            source="manual",
            client_request_id=body.client_request_id,
        )
    except WakeupConflict as exc:
        raise HTTPException(status_code=409, detail=str(exc)) from exc
    return {**await service.get_payload(), "log": log}
