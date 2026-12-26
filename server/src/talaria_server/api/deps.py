from __future__ import annotations

import secrets
from typing import Optional

from fastapi import Depends, HTTPException, Request, status
from fastapi.security import HTTPAuthorizationCredentials, HTTPBearer

_bearer = HTTPBearer(auto_error=False)


def _matches(expected: str, provided: str | None) -> bool:
    return bool(provided) and secrets.compare_digest(expected, provided)


async def require_auth(
    request: Request,
    credentials: Optional[HTTPAuthorizationCredentials] = Depends(_bearer),
) -> str:
    token = request.app.state.settings.talaria_token
    if credentials is None or credentials.scheme.lower() != "bearer" or not _matches(token, credentials.credentials):
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Invalid or missing bearer token",
            headers={"WWW-Authenticate": "Bearer"},
        )
    return credentials.credentials


def check_ws_auth(websocket, query_token: str | None = None) -> bool:
    settings = websocket.app.state.settings
    header = websocket.headers.get("authorization", "")
    provided = None
    if header.lower().startswith("bearer "):
        provided = header[7:].strip()
    elif query_token:
        provided = query_token
    return _matches(settings.talaria_token, provided)
