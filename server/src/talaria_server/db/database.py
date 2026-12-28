from __future__ import annotations

import asyncio
import os
from contextlib import asynccontextmanager
from pathlib import Path
from typing import Any, AsyncIterator

import aiosqlite

from .schema import SCHEMA_SQL


class Database:
    """Single-connection SQLite wrapper with serialized, transactional writes."""

    def __init__(self, path: Path | str):
        self.path = Path(path)
        self._conn: aiosqlite.Connection | None = None
        self._lock = asyncio.Lock()
        self._owner = None

    @property
    def conn(self) -> aiosqlite.Connection:
        if self._conn is None:
            raise RuntimeError("Database is not connected")
        return self._conn

    async def connect(self) -> None:
        parent_existed = self.path.parent.exists()
        self.path.parent.mkdir(parents=True, exist_ok=True)
        if not parent_existed and os.name == "posix":
            os.chmod(self.path.parent, 0o750)
        db_existed = self.path.exists()
        if not db_existed and os.name == "posix":
            try:
                fd = os.open(self.path, os.O_RDWR | os.O_CREAT | os.O_EXCL, 0o600)
                os.close(fd)
            except FileExistsError:
                db_existed = True
        conn = await aiosqlite.connect(self.path)
        conn.row_factory = aiosqlite.Row
        self._conn = conn
        await conn.execute("PRAGMA journal_mode=WAL")
        await conn.execute("PRAGMA foreign_keys=ON")
        await conn.execute("PRAGMA busy_timeout=5000")
        await conn.executescript(SCHEMA_SQL)
        async with conn.execute("PRAGMA table_info(messages)") as cur:
            columns = {row["name"] for row in await cur.fetchall()}
        if "context_consumed_at" not in columns:
            await conn.execute("ALTER TABLE messages ADD COLUMN context_consumed_at TEXT")
        await conn.commit()
        if not db_existed and os.name == "posix":
            euid = os.geteuid()
            for suffix in ("", "-wal", "-shm"):
                db_file = Path(f"{self.path}{suffix}")
                if db_file.exists() and db_file.stat().st_uid == euid:
                    os.chmod(db_file, 0o600)

    async def close(self) -> None:
        if self._conn is not None:
            await self._conn.close()
            self._conn = None

    @asynccontextmanager
    async def transaction(self) -> AsyncIterator[aiosqlite.Connection]:
        # Repository operations inside a turn share its commit and rollback.
        if self._owner is asyncio.current_task():
            yield self.conn
            return
        async with self._lock:
            conn = self.conn
            self._owner = asyncio.current_task()
            try:
                yield conn
                await conn.commit()
            except BaseException:
                await conn.rollback()
                raise
            finally:
                self._owner = None

    async def fetchone(self, sql: str, params: tuple[Any, ...] = ()) -> aiosqlite.Row | None:
        async with self.transaction() as conn:
            async with conn.execute(sql, params) as cur:
                return await cur.fetchone()

    async def fetchall(self, sql: str, params: tuple[Any, ...] = ()) -> list[aiosqlite.Row]:
        async with self.transaction() as conn:
            async with conn.execute(sql, params) as cur:
                return list(await cur.fetchall())
