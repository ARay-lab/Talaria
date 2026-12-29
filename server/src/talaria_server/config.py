from __future__ import annotations

import os
from dataclasses import dataclass, field
from pathlib import Path
from urllib.parse import urlsplit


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

    talaria_token: str = "talaria-dev-token"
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
    commands_file: Path | None = None
    assistant_name: str = "Hermes"
    assistant_avatar_url: str | None = None
    max_attachment_bytes: int = 5 * 1024 * 1024
    wakeup_scheduler_enabled: bool = True
    wakeup_hermes_url: str | None = None
    wakeup_hermes_key: str | None = None
    wakeup_mcp_token: str | None = None
    log_level: str = "INFO"

    @property
    def wakeup_configured(self) -> bool:
        # The regular profile has unrestricted notification tools.
        if not self.wakeup_hermes_url or not self.wakeup_hermes_key or not self.wakeup_mcp_token:
            return False
        try:
            url = urlsplit(self.wakeup_hermes_url)
            main = urlsplit(self.hermes_base_url)
            if url.scheme not in {"http", "https"} or not url.hostname or url.username is not None:
                return False
            if url.query or url.fragment:
                return False
            if (url.hostname, url.port, url.path.rstrip("/")) == (
                main.hostname, main.port, main.path.rstrip("/")
            ):
                return False
        except ValueError:
            return False
        credentials = {self.wakeup_hermes_key, self.wakeup_mcp_token}
        return len(credentials) == 2 and credentials.isdisjoint(
            {self.talaria_token, self.hermes_api_key}
        )

    @classmethod
    def from_env(cls) -> "Settings":
        commands_file = os.getenv("TALARIA_COMMANDS_FILE")
        bridge = os.getenv("HERMES_COMMAND_BRIDGE_URL")
        host_attachments = (os.getenv("TALARIA_HOST_ATTACHMENTS_DIR") or "").strip()
        return cls(
            talaria_token=os.getenv("TALARIA_TOKEN", "talaria-dev-token"),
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
            hermes_timeout_seconds=float(os.getenv("HERMES_TIMEOUT_SECONDS", "120")),
            commands_file=Path(commands_file).expanduser() if commands_file else None,
            assistant_name=os.getenv("TALARIA_ASSISTANT_NAME", "Hermes"),
            assistant_avatar_url=os.getenv("TALARIA_ASSISTANT_AVATAR_URL"),
            max_attachment_bytes=int(os.getenv("TALARIA_MAX_ATTACHMENT_BYTES", str(5 * 1024 * 1024))),
            wakeup_hermes_url=os.getenv("TALARIA_WAKEUP_HERMES_URL", "").strip().rstrip("/"),
            wakeup_hermes_key=os.getenv("TALARIA_WAKEUP_HERMES_KEY", "").strip(),
            wakeup_mcp_token=os.getenv("TALARIA_WAKEUP_MCP_TOKEN", "").strip(),
            wakeup_scheduler_enabled=_bool_env("TALARIA_WAKEUP_SCHEDULER_ENABLED", True),
            log_level=os.getenv("TALARIA_LOG_LEVEL", "INFO"),
        )
