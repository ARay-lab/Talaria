from __future__ import annotations

import json
import os
import sqlite3
import stat
import subprocess
import sys
import tarfile
from pathlib import Path

import httpx
import pytest
from httpx import ASGITransport

from talaria_server.config import Settings
from talaria_server.main import create_app

SCRIPT_PATH = Path(__file__).resolve().parents[1] / "scripts" / "migrate_docker_data.sh"


def _posix_can_access(
    path: Path,
    *,
    uid: int,
    gids: set[int],
    want_read: bool = False,
    want_write: bool = False,
    want_exec: bool = False,
    stop_at: Path,
) -> bool:
    """Evaluate POSIX kernel DAC permission checks across path components below stop_at."""
    chain: list[Path] = []
    cur = path.resolve()
    root = stop_at.resolve()
    while True:
        chain.append(cur)
        if cur == root or cur == cur.parent:
            break
        cur = cur.parent
    chain.reverse()

    def _mode_allows(st: os.stat_result, r: bool, w: bool, x: bool) -> bool:
        mode = stat.S_IMODE(st.st_mode)
        if uid == st.st_uid:
            shift = 6
        elif st.st_gid in gids:
            shift = 3
        else:
            shift = 0
        perms = (mode >> shift) & 0o7
        if r and not (perms & 0o4):
            return False
        if w and not (perms & 0o2):
            return False
        if x and not (perms & 0o1):
            return False
        return True

    # Must have execute (search/traverse) permission on every ancestor directory.
    for ancestor in chain[:-1]:
        if not _mode_allows(ancestor.stat(), r=False, w=False, x=True):
            return False
    return _mode_allows(chain[-1].stat(), r=want_read, w=want_write, x=want_exec)


def _create_mock_docker(tmp_path: Path) -> tuple[Path, Path]:
    """Create a mock `docker` CLI backed by real host directories and JSON state."""
    bin_dir = tmp_path / "mock-bin"
    bin_dir.mkdir(mode=0o755)
    state_file = tmp_path / "mock-docker-state.json"
    state_file.write_text(
        json.dumps(
            {
                "volumes": {},
                "containers": {},
                "events": [],
            }
        ),
        encoding="utf-8",
    )

    mock_docker = bin_dir / "docker"
    mock_docker.write_text(
        f"""#!{sys.executable}
import json
import os
import shlex
import subprocess
import sys
from pathlib import Path

STATE_PATH = Path({str(state_file)!r})
FAIL_STAGE = os.environ.get("MOCK_DOCKER_FAIL", "")
PYTHON_BIN = {sys.executable!r}


def load_state():
    return json.loads(STATE_PATH.read_text(encoding="utf-8"))


def save_state(state):
    STATE_PATH.write_text(json.dumps(state, indent=2), encoding="utf-8")


def main():
    args = sys.argv[1:]
    if not args:
        sys.exit(2)
    state = load_state()
    cmd = args[0]
    state["events"].append(args)

    if cmd == "volume" and len(args) >= 3 and args[1] == "inspect":
        vol = args[2]
        save_state(state)
        sys.exit(0 if vol in state["volumes"] else 1)

    if cmd == "inspect":
        fmt = None
        rest = args[1:]
        if rest and rest[0] == "-f":
            fmt = rest[1]
            rest = rest[2:]
        name = rest[0]
        save_state(state)
        if name not in state["containers"]:
            sys.exit(1)
        if fmt == "{{{{.State.Running}}}}":
            print("true" if state["containers"][name]["running"] else "false")
        sys.exit(0)

    if cmd == "stop":
        name = args[1]
        if name not in state["containers"]:
            sys.exit(1)
        state["containers"][name]["running"] = False
        save_state(state)
        sys.exit(0)

    if cmd == "start":
        name = args[1]
        if name not in state["containers"]:
            sys.exit(1)
        state["containers"][name]["running"] = True
        save_state(state)
        sys.exit(0)

    if cmd == "rename":
        old_name, new_name = args[1], args[2]
        if old_name not in state["containers"]:
            sys.exit(1)
        state["containers"][new_name] = state["containers"].pop(old_name)
        save_state(state)
        sys.exit(0)

    if cmd == "rm":
        name = args[-1]
        state["containers"].pop(name, None)
        save_state(state)
        sys.exit(0)

    if cmd == "run":
        i = 1
        rm = False
        detach = False
        name = None
        mounts = {{}}
        envs = {{}}
        user = None
        while i < len(args) and args[i].startswith("-"):
            flag = args[i]
            if flag == "--rm":
                rm = True
                i += 1
            elif flag == "-d":
                detach = True
                i += 1
            elif flag in ("-v", "--volume"):
                spec = args[i + 1]
                parts = spec.split(":")
                src, dst = parts[0], parts[1]
                if src in state["volumes"]:
                    host_src = state["volumes"][src]
                else:
                    host_src = src
                mounts[dst] = host_src
                i += 2
            elif flag == "--name":
                name = args[i + 1]
                i += 2
            elif flag in ("-p", "-e", "--user"):
                if flag == "-e":
                    k, _, v = args[i + 1].partition("=")
                    envs[k] = v
                elif flag == "--user":
                    user = args[i + 1]
                i += 2
            else:
                i += 1

        image = args[i]
        rest = args[i + 1 :]

        if detach:
            if FAIL_STAGE == "new_container":
                save_state(state)
                sys.stderr.write("injected docker run failure\\n")
                sys.exit(1)
            state["containers"][name] = {{
                "running": True,
                "image": image,
                "mounts": mounts,
                "envs": envs,
                "user": user,
            }}
            save_state(state)
            print("mock-container-id")
            sys.exit(0)

        save_state(state)
        # Execute ephemeral helper container command against real mounted directories.
        if rest[:2] == ["sh", "-c"]:
            script = rest[2]
            if FAIL_STAGE == "backup" and "tar czf" in script:
                sys.stderr.write("injected ENOSPC during backup\\n")
                sys.exit(1)
            if FAIL_STAGE == "copy" and "cp -a" in script:
                # Simulate partial copy before failing.
                dst_dir = Path(mounts["/dst"])
                (dst_dir / "partial.tmp").write_bytes(b"incomplete")
                sys.stderr.write("injected ENOSPC during copy\\n")
                sys.exit(1)
            # Rewrite container mount paths (/src, /dst, /backup) to host directories.
            rewritten = script
            for c_path, h_path in sorted(mounts.items(), key=lambda kv: -len(kv[0])):
                rewritten = rewritten.replace(c_path, h_path)
            # macOS uses shasum -a 256 instead of sha256sum if sha256sum is absent.
            preamble = (
                'if ! command -v sha256sum >/dev/null 2>&1; then '
                'sha256sum() {{ shasum -a 256 "$@"; }}; fi\\n'
            )
            proc = subprocess.run(["bash", "-c", preamble + rewritten])
            sys.exit(proc.returncode)

        if rest[:2] == ["python", "-c"]:
            code = rest[2]
            for c_path, h_path in sorted(mounts.items(), key=lambda kv: -len(kv[0])):
                code = code.replace(c_path, h_path)
            proc = subprocess.run([PYTHON_BIN, "-c", code])
            sys.exit(proc.returncode)

        sys.exit(0)

    save_state(state)
    sys.exit(0)


if __name__ == "__main__":
    main()
""",
        encoding="utf-8",
    )
    mock_docker.chmod(0o755)
    return bin_dir, state_file


def _seed_sqlite(db_path: Path, message_text: str) -> None:
    conn = sqlite3.connect(db_path)
    conn.execute("PRAGMA journal_mode=WAL")
    conn.execute("CREATE TABLE IF NOT EXISTS notes (id INTEGER PRIMARY KEY, body TEXT)")
    conn.execute("INSERT INTO notes (body) VALUES (?)", (message_text,))
    conn.commit()
    conn.close()


def _run_migration(
    *,
    bin_dir: Path,
    extra_env: dict[str, str],
    extra_args: list[str] | None = None,
) -> subprocess.CompletedProcess[str]:
    env = os.environ.copy()
    env["PATH"] = f"{bin_dir}:{env.get('PATH', '')}"
    env.update(extra_env)
    return subprocess.run(
        ["bash", str(SCRIPT_PATH), *(extra_args or [])],
        env=env,
        capture_output=True,
        text=True,
    )


@pytest.mark.asyncio
async def test_migration_script_happy_path_permissions_and_new_uploads(tmp_path: Path):
    bin_dir, state_file = _create_mock_docker(tmp_path)

    # Seed realistic source named volume (including a 0600 attachment).
    src_vol = tmp_path / "src-volume"
    src_vol.mkdir(mode=0o755)
    src_att_dir = src_vol / "attachments"
    src_att_dir.mkdir(mode=0o700)
    legacy_xlsx = b"PK\x03\x04migrated-xlsx-content"
    legacy_file = src_att_dir / "oldatt1.xlsx"
    legacy_file.write_bytes(legacy_xlsx)
    legacy_file.chmod(0o600)

    # Seed a real Talaria DB in the source volume using create_app so schema is exact.
    seed_settings = Settings(
        talaria_token="test-token",
        database_path=src_vol / "talaria.db",
        attachments_dir=src_att_dir,
        hermes_base_url="http://hermes.test",
        hermes_api_key="hermes-key",
    )
    seed_app = create_app(seed_settings)
    async with seed_app.router.lifespan_context(seed_app):
        await seed_app.state.services.repo.add_message(
            (await seed_app.state.services.repo.get_or_create_active_segment())["id"],
            role="user",
            content_md="历史聊天消息-验证保留",
            source_type="user",
        )

    state = json.loads(state_file.read_text(encoding="utf-8"))
    state["volumes"]["talaria-data"] = str(src_vol)
    state["containers"]["talaria-server"] = {
        "running": True,
        "image": "talaria-server",
        "mounts": {"/data": str(src_vol)},
        "envs": {},
    }
    state_file.write_text(json.dumps(state), encoding="utf-8")

    # Parent directory is traversable (like /srv/talaria mode 0755, outside 0700 $HOME).
    srv_root = tmp_path / "srv-talaria"
    srv_root.mkdir(mode=0o755)
    target_dir = srv_root / "data"
    backup_dir = srv_root / "backups"

    proc = _run_migration(
        bin_dir=bin_dir,
        extra_env={
            "SOURCE_VOLUME": "talaria-data",
            "CONTAINER_NAME": "talaria-server",
            "IMAGE_NAME": "talaria-server",
            "TALARIA_DATA_DIR": str(target_dir),
            "TALARIA_BACKUP_DIR": str(backup_dir),
            "TALARIA_TOKEN": "tok-123",
            "HERMES_API_KEY": "hermes-123",
        },
    )
    assert proc.returncode == 0, f"stdout:\n{proc.stdout}\nstderr:\n{proc.stderr}"

    # Verify container switch & rollback preservation.
    after_state = json.loads(state_file.read_text(encoding="utf-8"))
    assert "talaria-server" in after_state["containers"]
    new_c = after_state["containers"]["talaria-server"]
    assert new_c["running"] is True
    assert new_c["mounts"]["/data"] == str(target_dir)
    assert new_c["envs"]["TALARIA_HOST_ATTACHMENTS_DIR"] == str(target_dir / "attachments")
    rollback_containers = [k for k in after_state["containers"] if k.startswith("talaria-server-pre-migration-")]
    assert len(rollback_containers) == 1
    assert after_state["containers"][rollback_containers[0]]["running"] is False
    assert (src_vol / "talaria.db").is_file()  # original volume preserved

    # Verify backup directory (0700) and archive (0600) permissions and contents.
    assert stat.S_IMODE(backup_dir.stat().st_mode) == 0o700
    backups = list(backup_dir.glob("talaria-data-*.tar.gz"))
    assert len(backups) == 1
    backup_archive = backups[0]
    assert stat.S_IMODE(backup_archive.stat().st_mode) == 0o600
    with tarfile.open(backup_archive, "r:gz") as tf:
        names = {m.name.lstrip("./") for m in tf.getmembers()}
        assert "talaria.db" in names
        assert "attachments/oldatt1.xlsx" in names

    # Verify migrated data directory, DB, and attachment permissions.
    migrated_db = target_dir / "talaria.db"
    migrated_att_dir = target_dir / "attachments"
    migrated_old_att = migrated_att_dir / "oldatt1.xlsx"
    assert stat.S_IMODE(target_dir.stat().st_mode) == 0o750
    assert stat.S_IMODE(migrated_db.stat().st_mode) == 0o600
    assert stat.S_IMODE(migrated_att_dir.stat().st_mode) & 0o777 == 0o750
    assert stat.S_IMODE(migrated_old_att.stat().st_mode) == 0o640
    assert migrated_old_att.read_bytes() == legacy_xlsx

    # Boot app against migrated target dir, verify old history AND new upload permissions (0640).
    new_settings = Settings(
        talaria_token="tok-123",
        database_path=migrated_db,
        attachments_dir=migrated_att_dir,
        host_attachments_dir=migrated_att_dir,
        hermes_base_url="http://hermes.test",
        hermes_api_key="hermes-123",
    )
    new_app = create_app(new_settings)
    async with new_app.router.lifespan_context(new_app):
        async with httpx.AsyncClient(
            transport=ASGITransport(app=new_app), base_url="http://test"
        ) as client:
            headers = {"Authorization": "Bearer tok-123"}
            msgs = (await client.get("/api/v1/messages", headers=headers)).json()["messages"]
            assert any("历史聊天消息-验证保留" in m["content_md"] for m in msgs)

            up = await client.post(
                "/api/v1/attachments",
                headers=headers,
                files={"file": ("new_upload.xlsx", b"PK\x03\x04new-upload", "application/octet-stream")},
            )
            assert up.status_code == 201
            new_att_id = up.json()["id"]

    new_uploaded_file = migrated_att_dir / f"{new_att_id}.xlsx"
    assert new_uploaded_file.is_file()
    assert stat.S_IMODE(new_uploaded_file.stat().st_mode) == 0o640
    assert stat.S_IMODE(migrated_db.stat().st_mode) == 0o600

    # Verify cross-identity POSIX access boundaries across all path components:
    # 1) Talaria owner, 2) Hermes service user (different UID, member of shared GID),
    # 3) Unrelated host user (different UID, not in shared GID).
    owner_st = target_dir.stat()
    owner_uid = owner_st.st_uid
    shared_gid = owner_st.st_gid
    hermes_uid = owner_uid + 1001
    unrelated_uid = owner_uid + 2002
    unrelated_gid = shared_gid + 2002

    # Hermes CAN read both migrated old attachment and newly uploaded attachment.
    assert _posix_can_access(
        migrated_old_att, uid=hermes_uid, gids={shared_gid}, want_read=True, stop_at=srv_root
    )
    assert _posix_can_access(
        new_uploaded_file, uid=hermes_uid, gids={shared_gid}, want_read=True, stop_at=srv_root
    )
    # Hermes CANNOT read private chat DB or private backup archive.
    assert not _posix_can_access(
        migrated_db, uid=hermes_uid, gids={shared_gid}, want_read=True, stop_at=srv_root
    )
    assert not _posix_can_access(
        backup_archive, uid=hermes_uid, gids={shared_gid}, want_read=True, stop_at=srv_root
    )

    # Unrelated host user CANNOT read migrated attachment, new attachment, DB, or backup archive.
    for sensitive_path in (migrated_old_att, new_uploaded_file, migrated_db, backup_archive):
        assert not _posix_can_access(
            sensitive_path,
            uid=unrelated_uid,
            gids={unrelated_gid},
            want_read=True,
            stop_at=srv_root,
        )


def test_migration_refuses_non_empty_target_without_overwriting_or_stopping_container(tmp_path: Path):
    bin_dir, state_file = _create_mock_docker(tmp_path)

    src_vol = tmp_path / "src-volume"
    src_vol.mkdir()
    _seed_sqlite(src_vol / "talaria.db", "old-volume-message")

    # Pre-existing target directory already contains user data (e.g. from trying fresh install).
    target_dir = tmp_path / "srv-talaria" / "data"
    target_dir.mkdir(parents=True)
    _seed_sqlite(target_dir / "talaria.db", "existing-host-message")
    before_bytes = (target_dir / "talaria.db").read_bytes()

    state = json.loads(state_file.read_text(encoding="utf-8"))
    state["volumes"]["talaria-data"] = str(src_vol)
    state["containers"]["talaria-server"] = {"running": True, "mounts": {"/data": str(src_vol)}}
    state_file.write_text(json.dumps(state), encoding="utf-8")

    proc = _run_migration(
        bin_dir=bin_dir,
        extra_env={
            "TALARIA_DATA_DIR": str(target_dir),
            "TALARIA_BACKUP_DIR": str(tmp_path / "srv-talaria" / "backups"),
            "TALARIA_TOKEN": "tok",
            "HERMES_API_KEY": "key",
        },
    )
    assert proc.returncode != 0
    assert "not empty" in proc.stderr.lower()
    # Target DB was NOT overwritten.
    assert (target_dir / "talaria.db").read_bytes() == before_bytes
    conn = sqlite3.connect(target_dir / "talaria.db")
    rows = [r[0] for r in conn.execute("SELECT body FROM notes").fetchall()]
    conn.close()
    assert rows == ["existing-host-message"]
    # Existing container was NEVER stopped or replaced.
    after_state = json.loads(state_file.read_text(encoding="utf-8"))
    assert after_state["containers"]["talaria-server"]["running"] is True
    assert list(after_state["containers"].keys()) == ["talaria-server"]


@pytest.mark.parametrize("fail_stage", ["backup", "copy"])
def test_migration_aborts_on_backup_or_copy_failure_without_switching_mount(
    tmp_path: Path, fail_stage: str
):
    bin_dir, state_file = _create_mock_docker(tmp_path)

    src_vol = tmp_path / "src-volume"
    src_vol.mkdir()
    _seed_sqlite(src_vol / "talaria.db", "old-volume-message")
    (src_vol / "attachments").mkdir()
    (src_vol / "attachments" / "doc.pdf").write_bytes(b"%PDF-1.7\norig")

    state = json.loads(state_file.read_text(encoding="utf-8"))
    state["volumes"]["talaria-data"] = str(src_vol)
    state["containers"]["talaria-server"] = {"running": True, "mounts": {"/data": str(src_vol)}}
    state_file.write_text(json.dumps(state), encoding="utf-8")

    target_dir = tmp_path / "srv-talaria" / "data"
    backup_dir = tmp_path / "srv-talaria" / "backups"

    proc = _run_migration(
        bin_dir=bin_dir,
        extra_env={
            "MOCK_DOCKER_FAIL": fail_stage,
            "TALARIA_DATA_DIR": str(target_dir),
            "TALARIA_BACKUP_DIR": str(backup_dir),
            "TALARIA_TOKEN": "tok",
            "HERMES_API_KEY": "key",
        },
    )
    assert proc.returncode != 0
    # Target directory was NOT created/promoted and no staging leftovers remain.
    assert not target_dir.exists()
    assert list((tmp_path / "srv-talaria").glob("data.staging.*")) == []
    # Original container was NOT replaced and was restarted back to running.
    after_state = json.loads(state_file.read_text(encoding="utf-8"))
    assert list(after_state["containers"].keys()) == ["talaria-server"]
    assert after_state["containers"]["talaria-server"]["running"] is True
    assert after_state["containers"]["talaria-server"]["mounts"]["/data"] == str(src_vol)
    # Original volume remains intact.
    assert (src_vol / "attachments" / "doc.pdf").read_bytes() == b"%PDF-1.7\norig"


def test_migration_aborts_when_source_volume_missing_db(tmp_path: Path):
    bin_dir, state_file = _create_mock_docker(tmp_path)

    src_vol = tmp_path / "empty-src-volume"
    src_vol.mkdir()

    state = json.loads(state_file.read_text(encoding="utf-8"))
    state["volumes"]["talaria-data"] = str(src_vol)
    state["containers"]["talaria-server"] = {"running": True, "mounts": {"/data": str(src_vol)}}
    state_file.write_text(json.dumps(state), encoding="utf-8")

    target_dir = tmp_path / "srv-talaria" / "data"
    proc = _run_migration(
        bin_dir=bin_dir,
        extra_env={
            "TALARIA_DATA_DIR": str(target_dir),
            "TALARIA_BACKUP_DIR": str(tmp_path / "srv-talaria" / "backups"),
            "TALARIA_TOKEN": "tok",
            "HERMES_API_KEY": "key",
        },
    )
    assert proc.returncode != 0
    assert "talaria.db" in proc.stderr
    assert not target_dir.exists()
    after_state = json.loads(state_file.read_text(encoding="utf-8"))
    assert after_state["containers"]["talaria-server"]["running"] is True
