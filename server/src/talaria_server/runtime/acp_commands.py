"""Only forward advertised commands with compatible local queue semantics."""
import asyncio
from contextlib import suppress

from ..hermes.client import HermesError

NATIVE = {"model", "compress", "compact", "skills", "tools", "context", "usage",
          "version", "title", "undo"}


def advertised(runtime, sid):
    commands = {k: v for k, v in runtime.commands.get(sid, {}).items() if k in NATIVE}
    if "compress" in commands:
        commands.setdefault("compact", commands["compress"])
    return commands


async def execute(runtime, sid, text):
    name, *args = text.split(maxsplit=1)
    key = name.lower().removeprefix("/")
    if sid not in runtime.commands:
        # Hermes advertises asynchronously just after the new/load response.
        with suppress(TimeoutError):
            await asyncio.wait_for(runtime.commands_updated.wait(), 1)
    if not name.startswith("/") or key not in advertised(runtime, sid):
        raise HermesError("未知或未开放的指令，请输入 /help 查看可用指令")
    if key == "compact" and key not in runtime.commands[sid]:
        key = "compress"
    chunks = []
    async for event in runtime.stream_turn(sid, " ".join(["/" + key, *args]), command=True):
        if event.kind == "delta":
            chunks.append(event.text)
        elif event.kind == "outcome_unknown":
            raise HermesError("ACP 指令执行结果未确认，请核对后再试")
        elif event.kind in ("failed", "cancelled"):
            raise HermesError(event.error or "ACP 指令已取消")
    return {"reply": runtime.clean("".join(chunks))}


async def answer(chat, text):
    """Resolve a live clarification through the same locks as REST approvals."""
    args = text.split()
    if len(args) != 3:
        raise HermesError("请复制澄清卡上的 /answer 指令")
    _, key, option = args
    matches = []
    for pending in await chat.pending_turns():
        card = pending.get("pending_approval")
        if (card and card.get("approval_kind") == "clarify"
                and card["request_id"][-12:] == key and option in card["allowed_decisions"]):
            matches.append(card)
    if len(matches) != 1:
        raise HermesError("澄清卡已失效或选项无效")
    card = matches[0]
    await chat.submit_approval(card["turn_id"], request_id=card["request_id"], decision=option)
    return {"reply": "澄清答案已发送"}
