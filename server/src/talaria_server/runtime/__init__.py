from __future__ import annotations

from dataclasses import dataclass
from typing import Protocol


@dataclass(frozen=True)
class RuntimeCapabilities:
    reliable_recovery: bool = False
    native_system_instructions: bool = False
    dynamic_mcp: bool = False
    interactive_approvals: bool = False
    structured_commands: bool = False
    isolated_oneshot: bool = False


class AgentRuntime(Protocol):
    async def wakeup_turn(
        self,
        prompt: str,
        *,
        conversation: str,
        instructions: str | None = None,
    ) -> str: ...

    async def feed_generation_turn(
        self,
        prompt: str,
        *,
        conversation: str,
        instructions: str | None = None,
    ) -> str: ...
