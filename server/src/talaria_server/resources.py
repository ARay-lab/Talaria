"""Derived chat attachment index. Original attachment IDs remain valid."""
from __future__ import annotations

import asyncio
import hashlib
import json
import logging
import os
import uuid
from pathlib import Path

from .db.repository import VISIBLE_HISTORY, public_attachment

log = logging.getLogger(__name__)


def digest_file(path: Path) -> str:
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def share_storage(original: Path, duplicate: Path) -> None:
    # Both paths are immutable server-owned files. Replace only after linking
    # succeeds, so interrupted compaction leaves both download URLs usable.
    if original.samefile(duplicate) or original.is_symlink() or duplicate.is_symlink():
        return
    temp = duplicate.with_name(f".resource-{uuid.uuid4().hex}")
    os.link(original, temp)
    try:
        os.replace(temp, duplicate)
    finally:
        temp.unlink(missing_ok=True)


class ResourceLibrary:
    def __init__(self, db, root: Path):
        self.db = db
        self.root = root.resolve()
        self.lock = asyncio.Lock()

    async def _link_messages(self):
        while True:
            async with self.db.transaction() as conn:
                rows = await self.db.fetchall(
                    "SELECT id,attachments_json FROM messages WHERE role IN ('assistant','user') "
                    "AND id > COALESCE((SELECT through_id FROM resource_cursor WHERE id=1),0) "
                    "AND attachments_json != '[]' ORDER BY id LIMIT 100"
                )
                if not rows:
                    return
                links = []
                for row in rows:
                    try:
                        items = json.loads(row["attachments_json"])
                    except (ValueError, TypeError):
                        continue
                    if isinstance(items, list):
                        links.extend((row["id"], item["id"]) for item in items
                                     if isinstance(item, dict) and isinstance(item.get("id"), str))
                await conn.executemany(
                    "INSERT OR IGNORE INTO resource_links SELECT ?,id FROM attachments WHERE id=?",
                    links,
                )
                await conn.execute("INSERT OR REPLACE INTO resource_cursor VALUES(1,?)", (rows[-1]["id"],))
            if len(rows) < 100:
                return

    async def refresh(self):
        async with self.lock:
            await self._link_messages()
            rows = await self.db.fetchall(f"""
                SELECT DISTINCT a.id,a.path FROM resource_links l
                JOIN messages m ON m.id=l.message_id
                JOIN attachments a ON a.id=l.attachment_id
                LEFT JOIN resource_files f ON f.attachment_id=a.id
                WHERE f.digest IS NULL AND {VISIBLE_HISTORY}
            """)
            for row in rows:
                path = Path(row["path"])
                try:
                    if path.resolve().parent != self.root or path.is_symlink() or not path.is_file():
                        continue
                    digest = await asyncio.to_thread(digest_file, path)
                except OSError:
                    log.warning("Cannot index attachment %s", row["id"])
                    continue
                existing = await self.db.fetchone(
                    "SELECT a.path FROM resource_files f JOIN attachments a ON a.id=f.attachment_id "
                    "WHERE f.digest=? LIMIT 1", (digest,),
                )
                if existing:
                    original = Path(existing["path"])
                    try:
                        if (original.resolve().parent == self.root
                                and await asyncio.to_thread(digest_file, original) == digest):
                            await asyncio.to_thread(share_storage, original, path)
                    except OSError:
                        log.warning("Storage compaction skipped for %s", row["id"])
                async with self.db.transaction() as conn:
                    await conn.execute("INSERT OR IGNORE INTO resource_files VALUES(?,?)",
                                       (row["id"], digest))

    async def run(self):
        while True:
            await asyncio.sleep(30)
            try:
                await self.refresh()
            except Exception:
                log.exception("Resource indexing failed")

    async def search(self, *, q="", kind=None, sender=None, before=None, limit=40,
                     since=None, until=None, digest=None):
        await self.refresh()
        rows = await self.db.fetchall(f"""
            WITH history AS (
                SELECT a.*, f.digest, m.id AS message_id, m.role, m.created_at AS sent_at,
                    m.content_md, row_number() OVER (
                        PARTITION BY f.digest ORDER BY m.id DESC,a.id DESC
                    ) AS pos
                FROM resource_links l JOIN resource_files f USING(attachment_id)
                JOIN messages m ON m.id=l.message_id JOIN attachments a ON a.id=l.attachment_id
                WHERE {VISIBLE_HISTORY} AND (:digest IS NULL OR f.digest=:digest)
            ), matches AS (
                SELECT DISTINCT digest FROM history
                WHERE (:kind IS NULL OR kind=:kind) AND (:sender IS NULL OR role=:sender)
                AND (:since IS NULL OR sent_at>=:since) AND (:until IS NULL OR sent_at<:until)
                AND (instr(lower(filename),lower(:q)) OR instr(lower(content_md),lower(:q)))
            )
            SELECT * FROM history JOIN matches USING(digest)
            WHERE (:detail OR pos=1) AND (:before IS NULL OR
                (printf('%020d',message_id)||digest||id)<:before)
            ORDER BY message_id DESC,digest DESC,id DESC LIMIT :count
        """, dict(q=q, kind=kind, sender=sender, before=before, count=limit+1,
                  since=since, until=until, digest=digest, detail=digest is not None))
        items = [
            dict(id=r["digest"], attachment=public_attachment(dict(r)), message_id=r["message_id"],
                 sender=r["role"], sent_at=r["sent_at"])
            for r in rows[:limit]
        ]
        cursor = None
        if len(rows) > limit:
            last = items[-1]
            cursor = f"{last['message_id']:020d}{last['id']}{last['attachment']['id']}"
        return {"items": items, "next_cursor": cursor}
