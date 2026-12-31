from __future__ import annotations

import os
import re
from dataclasses import dataclass, field
from pathlib import Path


def _bool_env(name: str, default: bool = False) -> bool:
    raw = os.getenv(name)
    if raw is None:
        return default
    return raw.strip().lower() in {"1", "true", "yes", "on"}


def _path_env(name: str, default: Path) -> Path:
    raw = os.getenv(name)
    return Path(raw).expanduser() if raw else default


@dataclass(slots=True)
class Settings:
    """Runtime configuration. All values can be overridden via environment variables."""

    talaria_token: str = field(default="talaria-dev-token", repr=False)
    host: str = "0.0.0.0"
    port: int = 8765
    database_path: Path = field(default_factory=lambda: Path("data/talaria.db"))
    attachments_dir: Path = field(default_factory=lambda: Path("data/attachments"))
    host_attachments_dir: Path | None = None
    hermes_base_url: str = "http://127.0.0.1:8642"
    hermes_api_key: str | None = None
    hermes_model: str = "hermes-agent"
    hermes_session_key: str = "talaria-main"
    hermes_command_bridge_url: str | None = None
    hermes_timeout_seconds: float = 120.0
    acp_max_turn_seconds: float = 1800.0
    commands_file: Path | None = None
    assistant_name: str = "Hermes"
    assistant_avatar_url: str | None = None
    max_attachment_bytes: int = 5 * 1024 * 1024
    media_roots: list[Path] = field(default_factory=list)
    media_fetch_enabled: bool = True
    media_fetch_timeout_seconds: float = 6.0
    wakeup_scheduler_enabled: bool = True
    feed_autonomy_scheduler_enabled: bool = True
    feed_autonomy_timeout_seconds: float = 180.0
    log_level: str = "INFO"

    hermes_transport: str = "http"
    hermes_acp_command: str | None = field(default=None, repr=False)
    acp_cwd: Path = field(default_factory=Path.home)
    mcp_internal_url: str = field(default="", repr=False)
    mcp_token: str | None = field(default=None, repr=False)

    def __post_init__(self):
        if self.hermes_transport not in {"http", "acp", "auto"}:
            raise ValueError("TALARIA_HERMES_TRANSPORT must be http, acp or auto")
        if not self.mcp_internal_url:
            self.mcp_internal_url = f"http://127.0.0.1:{self.port}/mcp"
        self.acp_cwd = self.acp_cwd.expanduser().resolve()

    @classmethod
    def from_env(cls) -> "Settings":
        commands_file = os.getenv("TALARIA_COMMANDS_FILE")
        bridge = os.getenv("HERMES_COMMAND_BRIDGE_URL")
        host_attachments = (os.getenv("TALARIA_HOST_ATTACHMENTS_DIR") or "").strip()
        media_roots: list[Path] = []
        raw_roots = os.getenv("TALARIA_MEDIA_ROOTS", "")
        for piece in re.split(rf"[{re.escape(os.pathsep)},]", raw_roots):
            cleaned = piece.strip()
            if cleaned:
                media_roots.append(Path(cleaned).expanduser())
        return cls(
            talaria_token=os.getenv("TALARIA_TOKEN", "talaria-dev-token"),
            hermes_transport=os.getenv("TALARIA_HERMES_TRANSPORT", "http").strip().lower(),
            hermes_acp_command=os.getenv("HERMES_ACP_COMMAND", "").strip() or None,
            acp_cwd=_path_env("TALARIA_ACP_CWD", Path.home()),
            mcp_internal_url=os.getenv("TALARIA_MCP_INTERNAL_URL", "").strip(),
            mcp_token=os.getenv("TALARIA_MCP_TOKEN", "").strip() or None,
            host=os.getenv("TALARIA_HOST", "0.0.0.0"),
            port=int(os.getenv("TALARIA_PORT", "8765")),
            database_path=_path_env("TALARIA_DB_PATH", Path("data/talaria.db")),
            attachments_dir=_path_env("TALARIA_ATTACHMENTS_DIR", Path("data/attachments")),
            host_attachments_dir=Path(host_attachments).expanduser() if host_attachments else None,
            hermes_base_url=os.getenv("HERMES_BASE_URL", "http://127.0.0.1:8642").rstrip("/"),
            hermes_api_key=os.getenv("HERMES_API_KEY") or os.getenv("API_SERVER_KEY"),
            hermes_model=os.getenv("HERMES_MODEL", "hermes-agent"),
            hermes_session_key=os.getenv("HERMES_SESSION_KEY", "talaria-main"),
            hermes_command_bridge_url=bridge.rstrip("/") if bridge else None,
            acp_max_turn_seconds=float(os.getenv("TALARIA_ACP_MAX_TURN_SECONDS", "1800")),
            hermes_timeout_seconds=float(os.getenv("HERMES_TIMEOUT_SECONDS", "120")),
            commands_file=Path(commands_file).expanduser() if commands_file else None,
            assistant_name=os.getenv("TALARIA_ASSISTANT_NAME", "Hermes"),
            assistant_avatar_url=os.getenv("TALARIA_ASSISTANT_AVATAR_URL"),
            max_attachment_bytes=int(os.getenv("TALARIA_MAX_ATTACHMENT_BYTES", str(5 * 1024 * 1024))),
            media_roots=media_roots,
            media_fetch_enabled=_bool_env("TALARIA_MEDIA_FETCH_ENABLED", True),
            media_fetch_timeout_seconds=float(
                os.getenv("TALARIA_MEDIA_FETCH_TIMEOUT_SECONDS", "6")
            ),
            wakeup_scheduler_enabled=_bool_env("TALARIA_WAKEUP_SCHEDULER_ENABLED", True),
            feed_autonomy_scheduler_enabled=_bool_env(
                "TALARIA_FEED_AUTONOMY_SCHEDULER_ENABLED", True
            ),
            feed_autonomy_timeout_seconds=float(
                os.getenv("TALARIA_FEED_AUTONOMY_TIMEOUT_SECONDS", "180")
            ),
            log_level=os.getenv("TALARIA_LOG_LEVEL", "INFO"),
        )
