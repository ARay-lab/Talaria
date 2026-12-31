from __future__ import annotations

from dataclasses import dataclass
from typing import TYPE_CHECKING, Any, AsyncIterator, Protocol

if TYPE_CHECKING:
    from talaria_server.hermes.parser import HermesEvent


@dataclass(frozen=True)
class RuntimeCapabilities:
    reliable_recovery: bool = False
    native_system_instructions: bool = False
    dynamic_mcp: bool = False
    interactive_approvals: bool = False
    structured_commands: bool = False
    isolated_oneshot: bool = False


class AgentRuntime(Protocol):
    async def capabilities(self) -> RuntimeCapabilities: ...

    def stream_turn(
        self,
        text: str,
        *,
        segment_external_id: str,
        message_id: str | int,
        quote: dict[str, Any] | None = None,
        attachments: list[dict] | None = None,
        proactive_context: list[dict[str, Any]] | None = None,
        goal_index: str | None = None,
        channel_hint: str | None = None,
        session_key: str | None = None,
        interactive_approvals: bool = False,
        instructions: str | None = None,
    ) -> AsyncIterator[HermesEvent]: ...

    async def get_response(self, response_id: str) -> dict: ...

    async def stop_run(self, run_id: str) -> None: ...

    async def submit_approval(
        self,
        run_id: str,
        *,
        decision: str,
        request_id: str | None = None,
        execution_generation: int | None = None,
    ) -> dict[str, Any]: ...

    async def wakeup_turn(
        self,
        prompt: str,
        *,
        conversation: str,
        session_key: str,
        instructions: str | None = None,
    ) -> str: ...

    async def feed_generation_turn(
        self,
        prompt: str,
        *,
        conversation: str,
        session_key: str,
        instructions: str | None = None,
    ) -> str: ...

    async def health(self) -> dict[str, Any]: ...

    async def list_models(self) -> list[str]: ...

    async def list_skills(self) -> list[str] | None: ...

    async def close(self) -> None: ...
