from typing import Literal

from fastapi import APIRouter, Depends, HTTPException, Query, Request

from .deps import require_auth

router = APIRouter(prefix="/api/v1/resources", dependencies=[Depends(require_auth)])


@router.get("")
async def resources(request: Request, q: str = "", kind: Literal["image", "file"] | None = None,
                    sender: Literal["user", "assistant"] | None = None,
                    since: str | None = None, until: str | None = None,
                    before: str | None = None, limit: int = Query(40, ge=1, le=100)):
    return await request.app.state.resources.search(
        q=q.strip(), kind=kind, sender=sender, before=before, limit=limit, since=since, until=until,
    )


@router.get("/{digest}")
async def references(request: Request, digest: str, before: str | None = None,
                     limit: int = Query(40, ge=1, le=100)):
    result = await request.app.state.resources.search(digest=digest, before=before, limit=limit)
    if not result["items"] and not before:
        raise HTTPException(404, "Resource not found")
    return result
