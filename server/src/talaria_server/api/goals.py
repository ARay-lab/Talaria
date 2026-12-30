from __future__ import annotations

from fastapi import APIRouter, Depends, HTTPException, Path, Query, Request

from talaria_server.schemas import (
    GoalCreate,
    GoalLogCreate,
    GoalLogPatch,
    GoalPatch,
)
from talaria_server.services import NotFound

from .deps import require_auth

router = APIRouter()
SQLITE_MAX_INT = 9223372036854775807


def _goal_http_error(exc: Exception) -> HTTPException:
    if isinstance(exc, NotFound):
        return HTTPException(status_code=404, detail=str(exc))
    return HTTPException(status_code=422, detail=str(exc))


@router.get("/api/v1/goals", dependencies=[Depends(require_auth)])
async def list_goals(
    request: Request,
    status: str = Query(default="active"),
):
    services = request.app.state.services
    try:
        return await services.list_goals(status=status)
    except ValueError as exc:
        raise _goal_http_error(exc) from exc


@router.post("/api/v1/goals", status_code=201, dependencies=[Depends(require_auth)])
async def create_goal(payload: GoalCreate, request: Request):
    services = request.app.state.services
    try:
        return await services.create_goal(
            title=payload.title,
            description=payload.description,
            parent_id=payload.parent_id,
            status=payload.status,
            progress=payload.progress,
            allow_proactive=payload.allow_proactive,
        )
    except (NotFound, ValueError) as exc:
        raise _goal_http_error(exc) from exc


@router.get("/api/v1/goals/{goal_id}", dependencies=[Depends(require_auth)])
async def get_goal(
    request: Request,
    goal_id: int = Path(ge=1, le=SQLITE_MAX_INT),
    limit: int = Query(default=30, ge=1, le=100),
    before_id: int | None = Query(default=None, ge=1, le=SQLITE_MAX_INT),
    before_created_at: str | None = Query(default=None, min_length=1, max_length=64),
):
    services = request.app.state.services
    try:
        return await services.get_goal_detail(
            goal_id, limit=limit, before_id=before_id, before_created_at=before_created_at
        )
    except (NotFound, ValueError) as exc:
        raise _goal_http_error(exc) from exc


@router.patch("/api/v1/goals/{goal_id}", dependencies=[Depends(require_auth)])
async def patch_goal(
    payload: GoalPatch,
    request: Request,
    goal_id: int = Path(ge=1, le=SQLITE_MAX_INT),
):
    services = request.app.state.services
    raw = payload.model_dump(exclude_unset=True)
    changes = {
        key: value for key, value in raw.items() if key == "progress" or value is not None
    }
    try:
        return await services.update_goal(goal_id, changes)
    except (NotFound, ValueError) as exc:
        raise _goal_http_error(exc) from exc


@router.delete("/api/v1/goals/{goal_id}", dependencies=[Depends(require_auth)])
async def delete_goal(
    request: Request,
    goal_id: int = Path(ge=1, le=SQLITE_MAX_INT),
):
    services = request.app.state.services
    try:
        return await services.delete_goal(goal_id)
    except (NotFound, ValueError) as exc:
        raise _goal_http_error(exc) from exc


@router.post(
    "/api/v1/goals/{goal_id}/logs",
    status_code=201,
    dependencies=[Depends(require_auth)],
)
async def create_goal_log(
    payload: GoalLogCreate,
    request: Request,
    goal_id: int = Path(ge=1, le=SQLITE_MAX_INT),
):
    services = request.app.state.services
    try:
        return await services.add_goal_log(
            goal_id,
            content_md=payload.content_md,
            entry_type=payload.entry_type,
            author=payload.author,
        )
    except (NotFound, ValueError) as exc:
        raise _goal_http_error(exc) from exc


@router.patch(
    "/api/v1/goals/{goal_id}/logs/{log_id}",
    dependencies=[Depends(require_auth)],
)
async def patch_goal_log(
    payload: GoalLogPatch,
    request: Request,
    goal_id: int = Path(ge=1, le=SQLITE_MAX_INT),
    log_id: int = Path(ge=1, le=SQLITE_MAX_INT),
):
    services = request.app.state.services
    raw = payload.model_dump(exclude_unset=True)
    changes = {key: value for key, value in raw.items() if value is not None}
    try:
        return await services.update_goal_log(goal_id, log_id, changes)
    except (NotFound, ValueError) as exc:
        raise _goal_http_error(exc) from exc


@router.delete(
    "/api/v1/goals/{goal_id}/logs/{log_id}",
    dependencies=[Depends(require_auth)],
)
async def delete_goal_log(
    request: Request,
    goal_id: int = Path(ge=1, le=SQLITE_MAX_INT),
    log_id: int = Path(ge=1, le=SQLITE_MAX_INT),
):
    services = request.app.state.services
    try:
        return await services.delete_goal_log(goal_id, log_id)
    except (NotFound, ValueError) as exc:
        raise _goal_http_error(exc) from exc
