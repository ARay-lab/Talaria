from __future__ import annotations

from fastapi import APIRouter, Depends, HTTPException, Path, Query, Request
from fastapi.responses import StreamingResponse

from talaria_server.hermes import HermesError
from talaria_server.schemas import (
    CommandExec,
    MessageCreate,
    MessageSearch,
    TurnApprovalCreate,
    TurnReorder,
)
from talaria_server.services import sse_event
from talaria_server.turns import AttachmentNotFound, Conflict, TurnNotFound

from .deps import require_auth

router = APIRouter()


@router.get("/api/v1/messages", dependencies=[Depends(require_auth)])
async def list_messages(
    request: Request,
    after_id: int | None = Query(default=None, ge=1),
    before_id: int | None = Query(default=None, ge=1),
    limit: int = Query(default=300, ge=1, le=1000),
):
    repo = request.app.state.repo
    cursor = await repo.latest_event_id()
    if after_id is not None and before_id is not None:
        raise HTTPException(422, "只能指定一个分页方向")
    messages = await repo.list_messages(after_id=after_id, before_id=before_id, limit=limit + 1)
    has_more = len(messages) > limit
    if has_more:
        extra = (max if after_id is not None else min)(messages, key=lambda m: m["id"])
        messages.remove(extra)
    page = {"messages": messages, "has_more": has_more}
    if before_id is not None:
        return page
    pending = await request.app.state.services.chat.pending_turns()
    # A long running turn or reordered queue may predate the latest page.
    # Include missing user rows on bootstrap, keeping deltas lightweight.
    if after_id is None:
        included = {m["id"] for m in messages}
        for turn in pending:
            if turn["turn_id"] not in included:
                turn["message"] = await repo.get_message(turn["turn_id"])
    return {
        **page,
        "latest_event_id": cursor,
        "turn_protocol": 1,
        "atomic_interrupt": True,
        "queue_controls": True,
        "pending": pending,
        "submitted_cards": [
            r[0] for r in await repo.db.fetchall("SELECT card_id FROM turns WHERE card_id IS NOT NULL")
        ],
        "cancelled_queued_turns": [
            r[0]
            for r in await repo.db.fetchall(
                "SELECT t.turn_id FROM turns t "
                "JOIN messages m ON m.id = t.result_id "
                "WHERE m.source_type = 'cancelled_queued'"
            )
        ],
    }


@router.post("/api/v1/messages/search", dependencies=[Depends(require_auth)])
async def search_messages(payload: MessageSearch, request: Request):
    # Keep private search terms out of URLs and access logs.
    return await request.app.state.repo.search_messages(
        payload.query, payload.before_id, payload.limit
    )


@router.get("/api/v1/messages/{message_id:int}/context", dependencies=[Depends(require_auth)])
async def message_context(request: Request, message_id: int = Path(ge=1, le=9223372036854775807)):
    messages = await request.app.state.repo.message_context(message_id)
    if not any(m["id"] == message_id for m in messages):
        raise HTTPException(404, "消息不存在")
    return {"messages": messages}


@router.get("/api/v1/messages/{message_id:int}", dependencies=[Depends(require_auth)])
async def get_message(message_id: int, request: Request):
    message = await request.app.state.repo.get_message(message_id)
    if message is None:
        raise HTTPException(404, "消息不存在")
    return message


async def submit_message(payload: MessageCreate, request: Request):
    services = request.app.state.services
    try:
        attachments = await services.chat.resolve_attachments(payload.attachment_ids)
    except AttachmentNotFound as exc:
        raise HTTPException(status_code=422, detail=f"Unknown attachment: {exc}") from exc
    except ValueError as exc:
        raise HTTPException(413, detail=str(exc)) from exc

    return await services.chat.submit(
        payload.text,
        quote_ref=payload.quote_ref,
        attachments=attachments,
        source_type=payload.source_type,
        client_request_id=payload.client_request_id,
        interrupt_turn_id=payload.interrupt_turn_id,
    )


@router.post("/api/v1/turns", status_code=202, dependencies=[Depends(require_auth)])
async def start_turn(payload: MessageCreate, request: Request):
    return await submit_message(payload, request)


@router.post("/api/v1/turns/reorder", dependencies=[Depends(require_auth)])
async def reorder_turns(payload: TurnReorder, request: Request):
    services = request.app.state.services
    return await services.chat.reorder_turns(payload.turn_ids)


@router.post("/api/v1/turns/{turn_id:int}/send-now", dependencies=[Depends(require_auth)])
async def send_turn_now(request: Request, turn_id: int = Path(ge=1, le=9223372036854775807)):
    services = request.app.state.services
    try:
        return await services.chat.send_now(turn_id)
    except TurnNotFound as exc:
        raise HTTPException(404, "回合不存在") from exc
    except Conflict as exc:
        raise HTTPException(409, str(exc)) from exc


@router.get("/api/v1/turns/{turn_id}", dependencies=[Depends(require_auth)])
async def turn_status(turn_id: int, request: Request):
    status = await request.app.state.services.chat.status(turn_id)
    if not status:
        raise HTTPException(404, "回合不存在")
    return status


@router.post("/api/v1/turns/{turn_id:int}/approval", dependencies=[Depends(require_auth)])
async def submit_turn_approval(
    payload: TurnApprovalCreate,
    request: Request,
    turn_id: int = Path(ge=1, le=9223372036854775807),
):
    services = request.app.state.services
    try:
        return await services.chat.submit_approval(
            turn_id,
            decision=payload.decision,
            request_id=payload.resolved_request_id(),
        )
    except TurnNotFound as exc:
        raise HTTPException(404, "回合不存在") from exc
    except Conflict as exc:
        raise HTTPException(409, str(exc)) from exc
    except ValueError as exc:
        raise HTTPException(422, str(exc)) from exc
    except HermesError as exc:
        raise HTTPException(502, str(exc)) from exc


@router.post("/api/v1/messages", dependencies=[Depends(require_auth)])
async def send_message(payload: MessageCreate, request: Request):
    turn = await submit_message(payload, request)
    return await stream_turn(turn["turn_id"], request)


@router.get("/api/v1/turns/{turn_id}/stream", dependencies=[Depends(require_auth)])
async def stream_turn(turn_id: int, request: Request, since: int = 0):
    await turn_status(turn_id, request)

    async def event_stream():
        async for event in request.app.state.services.chat.stream(turn_id, since):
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
async def stop_message(request: Request, turn_id: int | None = None):
    chat = request.app.state.services.chat
    stopped = await chat.stop_active(turn_id)
    if turn_id is None:
        return {"stopped": stopped}
    return {"stopped": stopped, "turn": await chat.status(turn_id)}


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
