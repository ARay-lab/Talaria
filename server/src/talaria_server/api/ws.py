from __future__ import annotations

import asyncio
from contextlib import suppress

from fastapi import APIRouter, WebSocket, WebSocketDisconnect

from .deps import check_ws_auth

# Replay in bounded pages so long offline catch-up is never truncated at a
# single page limit (a WS reconnect can span thousands of events).
REPLAY_PAGE_SIZE = 5000

router = APIRouter()


@router.websocket("/api/v1/ws")
async def websocket_events(websocket: WebSocket) -> None:
    if not check_ws_auth(websocket, websocket.query_params.get("token")):
        await websocket.close(code=1008)
        return

    repo = websocket.app.state.repo
    bus = websocket.app.state.bus

    try:
        since = max(0, int(websocket.query_params.get("since", "0")))
    except ValueError:
        since = 0

    # Without a history snapshot the client wants only new events. Capture
    # the boundary before accepting. Replay covers the gap until subscribe.
    if websocket.query_params.get("since") == "-1":
        since = await repo.latest_event_id()
    await websocket.accept()
    queue = await bus.subscribe()
    send_lock = asyncio.Lock()
    last_event_id = since

    async def send_json(payload: dict) -> None:
        async with send_lock:
            await websocket.send_json(payload)

    async def sender() -> None:
        nonlocal last_event_id
        # Subscribe before replay; filter replay/live overlap by event_id.
        cursor = since
        while True:
            batch = await repo.list_events(since=cursor, limit=REPLAY_PAGE_SIZE)
            if not batch:
                break
            for event in batch:
                if event.event_id > last_event_id:
                    await send_json(event.as_dict())
                    last_event_id = event.event_id
            cursor = batch[-1].event_id
            if len(batch) < REPLAY_PAGE_SIZE:
                break
        health_mode = websocket.query_params.get("health", "")
        if health_mode.lower() in {"1", "true", "yes"}:
            services = websocket.app.state.services
            await services.probe_hermes_health()
            await send_json(
                {
                    "type": "server.health",
                    "payload": services.server_health_payload(),
                }
            )
        while True:
            event = await queue.get()
            if event.event_id > last_event_id:
                await send_json(event.as_dict())
                last_event_id = event.event_id

    async def receiver() -> None:
        while True:
            try:
                data = await websocket.receive_json()
            except ValueError:
                # Ignore malformed client frames instead of killing the socket.
                continue
            if isinstance(data, dict) and data.get("type") == "ping":
                await send_json({"type": "pong"})

    sender_task = asyncio.create_task(sender())
    receiver_task = asyncio.create_task(receiver())
    try:
        done, pending = await asyncio.wait(
            {sender_task, receiver_task}, return_when=asyncio.FIRST_COMPLETED
        )
        for task in pending:
            task.cancel()
            with suppress(asyncio.CancelledError, Exception):
                await task
        for task in done:
            with suppress(WebSocketDisconnect, asyncio.CancelledError):
                task.result()
    except (WebSocketDisconnect, RuntimeError):
        pass
    finally:
        bus.unsubscribe(queue)
