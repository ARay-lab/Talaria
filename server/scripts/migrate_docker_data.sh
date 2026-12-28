#!/usr/bin/env bash
set -euo pipefail
umask 077

# Safely migrate an existing Talaria Docker named volume (e.g. talaria-data:/data)
# to a dedicated host directory with least-privilege permissions and rollback safety.
#
# Environment variables:
#   CONTAINER_NAME          Existing/new Docker container name (default: talaria-server)
#   IMAGE_NAME              Docker image name (default: talaria-server)
#   SOURCE_VOLUME           Existing Docker named volume (default: talaria-data)
#   TALARIA_DATA_DIR        New empty host directory for /data (default: /srv/talaria/data)
#   TALARIA_BACKUP_DIR      Private 0700 host backup directory (default: /srv/talaria/backups)
#   HERMES_GROUP            Optional dedicated shared group for Hermes attachment read access
#   HERMES_USER             Optional Hermes username for POSIX ACL fallback (requires setfacl)
#   TALARIA_CONTAINER_USER  Optional --user uid:gid for the recreated container
#   TALARIA_PORT            Host port mapping (default: 8765)
#   READY_TIMEOUT_SECONDS   Seconds to wait for container /health readiness (default: 15)
#   TALARIA_TOKEN           Required unless --migrate-only is passed
#   HERMES_BASE_URL         Default: http://host.docker.internal:8642
#   HERMES_API_KEY          Required unless --migrate-only is passed

MIGRATE_ONLY=0
for arg in "$@"; do
  case "$arg" in
    --migrate-only) MIGRATE_ONLY=1 ;;
    -h|--help)
      sed -n '4,23p' "$0"
      exit 0
      ;;
    *)
      echo "ERROR: Unknown argument: $arg" >&2
      exit 2
      ;;
  esac
done

CONTAINER_NAME="${CONTAINER_NAME:-talaria-server}"
IMAGE_NAME="${IMAGE_NAME:-talaria-server}"
SOURCE_VOLUME="${SOURCE_VOLUME:-talaria-data}"
TALARIA_DATA_DIR="${TALARIA_DATA_DIR:-/srv/talaria/data}"
TALARIA_BACKUP_DIR="${TALARIA_BACKUP_DIR:-/srv/talaria/backups}"
HERMES_GROUP="${HERMES_GROUP:-}"
HERMES_USER="${HERMES_USER:-}"
TALARIA_CONTAINER_USER="${TALARIA_CONTAINER_USER:-}"
TALARIA_PORT="${TALARIA_PORT:-8765}"
READY_TIMEOUT_SECONDS="${READY_TIMEOUT_SECONDS:-15}"
HERMES_BASE_URL="${HERMES_BASE_URL:-http://host.docker.internal:8642}"
TALARIA_TOKEN="${TALARIA_TOKEN:-}"
HERMES_API_KEY="${HERMES_API_KEY:-}"

STAGING_ROOT=""
PROMOTED_IN_THIS_RUN=0
PROBE_CONTAINER_ID=""
NEW_CONTAINER_ID=""
LIVE_PORT_PUBLISHED=0
PRE_LIVE_SIGNATURE=""
WAS_RUNNING=0
CONTAINER_EXISTS=0
CONTAINER_STOPPED=0
CONTAINER_RENAMED=0
BACKUP_CONTAINER=""
TARGET_PREEXISTED=0
MIGRATION_SUCCEEDED=0

# Direct loopback /health check using http.client so HTTP_PROXY/http_proxy are always bypassed.
HEALTH_PROBE_PY='import http.client, sys
conn = http.client.HTTPConnection("127.0.0.1", 8765, timeout=2)
try:
    conn.request("GET", "/health")
    resp = conn.getresponse()
    resp.read()
    sys.exit(0 if resp.status == 200 else 1)
finally:
    conn.close()
'

# Snapshot SQLite table counts/max rowids and attachment filenames/sizes to detect whether the
# live container accepted any confirmed writes after publishing the service port.
DATA_SIGNATURE_PY='import json, pathlib, sqlite3
root = pathlib.Path("/dst")
att_dir = root / "attachments"
files = []
if att_dir.is_dir():
    for p in sorted(att_dir.rglob("*")):
        if p.is_file():
            files.append([str(p.relative_to(att_dir)), p.stat().st_size])
tables = {}
db_path = root / "talaria.db"
if db_path.is_file():
    conn = sqlite3.connect(str(db_path), timeout=5)
    try:
        names = [
            row[0]
            for row in conn.execute(
                "SELECT name FROM sqlite_master WHERE type = ? AND name NOT LIKE ? ORDER BY name",
                ("table", "sqlite_%"),
            ).fetchall()
        ]
        for name in names:
            qname = "\"" + name.replace("\"", "\"\"") + "\""
            try:
                cnt, max_id = conn.execute(f"SELECT COUNT(*), COALESCE(MAX(rowid), 0) FROM {qname}").fetchone()
            except sqlite3.OperationalError:
                cnt = conn.execute(f"SELECT COUNT(*) FROM {qname}").fetchone()[0]
                max_id = 0
            tables[name] = [cnt, max_id]
    finally:
        conn.close()
print(json.dumps({"files": files, "tables": tables}, sort_keys=True))
'

compute_data_signature() {
  local dir="$1"
  local sig_args=(run --rm -v "${dir}:/dst")
  if [ -n "$TALARIA_CONTAINER_USER" ]; then
    sig_args+=(--user "$TALARIA_CONTAINER_USER")
  fi
  sig_args+=("$IMAGE_NAME" python -c "$DATA_SIGNATURE_PY")
  docker "${sig_args[@]}"
}

wait_for_container_ready() {
  local target_ref="$1"
  local label="$2"
  local deadline=$(( $(date +%s) + READY_TIMEOUT_SECONDS ))
  while :; do
    if [ "$(docker inspect -f '{{.State.Running}}' "$target_ref" 2>/dev/null || echo false)" != "true" ]; then
      echo "ERROR: $label ($target_ref) exited unexpectedly during startup." >&2
      return 1
    fi
    if docker exec "$target_ref" python -c "$HEALTH_PROBE_PY" >/dev/null 2>&1; then
      return 0
    fi
    if [ "$(date +%s)" -ge "$deadline" ]; then
      echo "ERROR: $label ($target_ref) did not pass /health readiness within ${READY_TIMEOUT_SECONDS}s." >&2
      return 1
    fi
    sleep 1
  done
}

cleanup_on_exit() {
  local exit_code=$?
  trap - EXIT
  if [ "$MIGRATION_SUCCEEDED" -eq 1 ]; then
    exit 0
  fi

  # Always stop and remove any isolated portless probe container first.
  if [ -n "$PROBE_CONTAINER_ID" ]; then
    docker rm -f "$PROBE_CONTAINER_ID" >/dev/null 2>&1 || true
    PROBE_CONTAINER_ID=""
  fi

  if [ -n "$STAGING_ROOT" ] && [ -e "$STAGING_ROOT" ]; then
    rm -rf "$STAGING_ROOT" || true
  fi

  # If the live service port was already published, check whether any writes were committed
  # to TALARIA_DATA_DIR before deciding whether it is safe to roll back to the old volume.
  if [ "$LIVE_PORT_PUBLISHED" -eq 1 ] && [ -e "$TALARIA_DATA_DIR" ]; then
    local post_live_signature
    post_live_signature="$(compute_data_signature "$TALARIA_DATA_DIR" 2>/dev/null || echo "__signature_error__")"
    if [ -z "$PRE_LIVE_SIGNATURE" ] || [ "$post_live_signature" != "$PRE_LIVE_SIGNATURE" ]; then
      if [ -n "$NEW_CONTAINER_ID" ] && [ "$(docker inspect -f '{{.State.Running}}' "$NEW_CONTAINER_ID" 2>/dev/null || echo false)" = "true" ]; then
        echo "WARNING: Readiness check failed AFTER confirmed writes were committed to $TALARIA_DATA_DIR." >&2
        echo "Keeping live container $CONTAINER_NAME ($NEW_CONTAINER_ID) running on $TALARIA_DATA_DIR so confirmed data stays available; skipping rollback to stale volume '$SOURCE_VOLUME'." >&2
      else
        echo "WARNING: Live container exited AFTER confirmed writes were committed to $TALARIA_DATA_DIR." >&2
        echo "Preserving $TALARIA_DATA_DIR and skipping rollback to stale volume '$SOURCE_VOLUME' so confirmed writes are not hidden." >&2
      fi
      echo "Migration exited with errors (exit $exit_code). Original volume '$SOURCE_VOLUME' was not modified." >&2
      exit "$exit_code"
    fi
  fi

  # Safe to clean up newly created container (zero confirmed writes occurred on TALARIA_DATA_DIR).
  if [ -n "$NEW_CONTAINER_ID" ]; then
    echo "Stopping and removing newly created container $NEW_CONTAINER_ID..." >&2
    docker rm -f "$NEW_CONTAINER_ID" >/dev/null 2>&1 || true
    NEW_CONTAINER_ID=""
  fi

  if [ "$PROMOTED_IN_THIS_RUN" -eq 1 ] && [ -e "$TALARIA_DATA_DIR" ]; then
    rm -rf "$TALARIA_DATA_DIR" || true
    if [ "$TARGET_PREEXISTED" -eq 1 ]; then
      mkdir -m 0750 "$TALARIA_DATA_DIR" || true
    fi
  fi

  if [ "$CONTAINER_RENAMED" -eq 1 ] && [ -n "$BACKUP_CONTAINER" ]; then
    echo "Rolling back container switch: $BACKUP_CONTAINER -> $CONTAINER_NAME" >&2
    docker rm -f "$CONTAINER_NAME" >/dev/null 2>&1 || true
    docker rename "$BACKUP_CONTAINER" "$CONTAINER_NAME" >/dev/null 2>&1 || true
    CONTAINER_RENAMED=0
  fi
  if [ "$WAS_RUNNING" -eq 1 ] && [ "$CONTAINER_STOPPED" -eq 1 ] && [ "$CONTAINER_EXISTS" -eq 1 ]; then
    echo "Restarting original container $CONTAINER_NAME after failed migration..." >&2
    docker start "$CONTAINER_NAME" >/dev/null 2>&1 || true
  fi
  echo "Migration aborted (exit $exit_code). Original volume '$SOURCE_VOLUME' was not modified." >&2
  exit "$exit_code"
}

trap cleanup_on_exit EXIT

# 1. Pre-flight checks (before stopping old container or touching any data).
if [ "$MIGRATE_ONLY" -eq 0 ]; then
  if [ -z "$TALARIA_TOKEN" ] || [ -z "$HERMES_API_KEY" ]; then
    echo "ERROR: TALARIA_TOKEN and HERMES_API_KEY must be set (or pass --migrate-only)." >&2
    exit 1
  fi
fi

if [ -n "$HERMES_USER" ] && ! command -v setfacl >/dev/null 2>&1; then
  echo "ERROR: HERMES_USER is set but setfacl is not available; use HERMES_GROUP or install acl tools." >&2
  exit 1
fi

if ! docker volume inspect "$SOURCE_VOLUME" >/dev/null 2>&1; then
  echo "ERROR: Source Docker volume '$SOURCE_VOLUME' does not exist." >&2
  exit 1
fi

if ! docker run --rm -v "${SOURCE_VOLUME}:/src:ro" alpine sh -c 'test -f /src/talaria.db'; then
  echo "ERROR: Source volume '$SOURCE_VOLUME' does not contain /data/talaria.db." >&2
  exit 1
fi

if [ -e "$TALARIA_DATA_DIR" ]; then
  if [ ! -d "$TALARIA_DATA_DIR" ]; then
    echo "ERROR: Target path exists and is not a directory: $TALARIA_DATA_DIR" >&2
    exit 1
  fi
  if [ -n "$(ls -A "$TALARIA_DATA_DIR")" ]; then
    echo "ERROR: Target directory is not empty: $TALARIA_DATA_DIR" >&2
    echo "Refusing to overwrite existing data. Inspect/merge manually or choose a new empty TALARIA_DATA_DIR." >&2
    exit 1
  fi
  TARGET_PREEXISTED=1
fi

if docker inspect "$CONTAINER_NAME" >/dev/null 2>&1; then
  CONTAINER_EXISTS=1
  if [ "$(docker inspect -f '{{.HostConfig.AutoRemove}}' "$CONTAINER_NAME" 2>/dev/null || echo false)" = "true" ]; then
    echo "ERROR: Existing container '$CONTAINER_NAME' was started with --rm (AutoRemove=true)." >&2
    echo "Stopping it would immediately delete the container and prevent rollback." >&2
    echo "Recreate it without --rm (keeping volume '$SOURCE_VOLUME') before migrating, or manage container lifecycle manually with --migrate-only." >&2
    exit 1
  fi
  if [ "$(docker inspect -f '{{.State.Running}}' "$CONTAINER_NAME" 2>/dev/null || echo false)" = "true" ]; then
    WAS_RUNNING=1
  fi
fi

PARENT_DIR="$(dirname "$TALARIA_DATA_DIR")"
if [ ! -d "$PARENT_DIR" ]; then
  mkdir -p -m 0755 "$PARENT_DIR"
fi

# 2. Stop existing container cleanly so SQLite WAL flushes with no concurrent writes.
if [ "$WAS_RUNNING" -eq 1 ]; then
  echo "Stopping existing container $CONTAINER_NAME..."
  docker stop "$CONTAINER_NAME" >/dev/null
  CONTAINER_STOPPED=1
fi

# 3. Create restricted backup directory (0700) and private archive (0600).
TS="$(date +%Y%m%d-%H%M%S)"
mkdir -p -m 0700 "$TALARIA_BACKUP_DIR"
chmod 0700 "$TALARIA_BACKUP_DIR"
BACKUP_ARCHIVE="${TALARIA_BACKUP_DIR}/talaria-data-${TS}.tar.gz"
BACKUP_BASENAME="$(basename "$BACKUP_ARCHIVE")"

echo "Backing up volume '$SOURCE_VOLUME' to $BACKUP_ARCHIVE (mode 0600)..."
docker run --rm \
  -v "${SOURCE_VOLUME}:/src:ro" \
  -v "${TALARIA_BACKUP_DIR}:/backup" \
  alpine sh -c "umask 077 && tar czf '/backup/${BACKUP_BASENAME}' -C /src . && chmod 0600 '/backup/${BACKUP_BASENAME}'"
chmod 0600 "$BACKUP_ARCHIVE"

# Consume full archive listing to EOF (never close pipe early / no SIGPIPE under pipefail).
if ! tar tzf "$BACKUP_ARCHIVE" | awk '/^(\.\/)?talaria\.db$/ {found=1} END {exit !found}'; then
  echo "ERROR: Backup archive verification failed (talaria.db missing in $BACKUP_ARCHIVE)." >&2
  exit 1
fi

# 4. Copy complete /data inside a private 0700 outer quarantine directory.
#    cp -a /src/. /dst/ may copy the source volume's 0755 mode onto STAGING_DATA,
#    so STAGING_ROOT stays 0700 throughout copy, verification, and permission tightening.
STAGING_ROOT="${TALARIA_DATA_DIR}.staging.$$"
STAGING_DATA="${STAGING_ROOT}/data"
mkdir -m 0700 "$STAGING_ROOT"
chmod 0700 "$STAGING_ROOT"
mkdir -m 0700 "$STAGING_DATA"

echo "Copying complete /data from '$SOURCE_VOLUME' into private staging quarantine..."
docker run --rm \
  -v "${SOURCE_VOLUME}:/src:ro" \
  -v "${STAGING_DATA}:/dst" \
  alpine sh -c 'cp -a /src/. /dst/'
mkdir -p -m 0750 "${STAGING_DATA}/attachments"

# 5. Integrity verification: compare full SHA-256 manifest + SQLite PRAGMA integrity_check.
echo "Verifying migrated file manifest (SHA-256) and SQLite integrity..."
SRC_MANIFEST="$(docker run --rm -v "${SOURCE_VOLUME}:/src:ro" alpine sh -c 'cd /src && find . -type f | LC_ALL=C sort | while IFS= read -r f; do sha256sum "$f"; done')"
DST_MANIFEST="$(docker run --rm -v "${STAGING_DATA}:/dst:ro" alpine sh -c 'cd /dst && find . -type f | LC_ALL=C sort | while IFS= read -r f; do sha256sum "$f"; done')"

if [ -z "$SRC_MANIFEST" ] || [ "$SRC_MANIFEST" != "$DST_MANIFEST" ]; then
  echo "ERROR: File manifest mismatch between source volume and staging directory." >&2
  exit 1
fi

DB_CHECK="$(docker run --rm -v "${STAGING_DATA}:/dst" "$IMAGE_NAME" python -c 'import sqlite3; c=sqlite3.connect("/dst/talaria.db"); print(c.execute("PRAGMA integrity_check").fetchone()[0]); c.close()')"
if [ "$DB_CHECK" != "ok" ]; then
  echo "ERROR: SQLite integrity check failed: $DB_CHECK" >&2
  exit 1
fi

# 6. Apply ownership & least-privilege permissions inside the 0700 quarantine before promotion.
#    - Data dir: 0750 (owner rwx, Hermes group rx for traversal, others ---)
#    - SQLite files: 0600 (owner rw only; Hermes & unrelated users cannot read chat DB)
#    - Attachments dir: 2750 (setgid so future uploads inherit group; others ---)
#    - Attachment files: 0640 (owner rw, Hermes group r, others ---)
if [ -n "$TALARIA_CONTAINER_USER" ] && [ "$(id -u)" -eq 0 ]; then
  chown -R "$TALARIA_CONTAINER_USER" "$STAGING_DATA"
fi

if [ -n "$HERMES_GROUP" ]; then
  chgrp "$HERMES_GROUP" "$STAGING_DATA"
  chgrp -R "$HERMES_GROUP" "${STAGING_DATA}/attachments"
fi

chmod 0750 "$STAGING_DATA"
for db_file in "${STAGING_DATA}/talaria.db" "${STAGING_DATA}/talaria.db-wal" "${STAGING_DATA}/talaria.db-shm"; do
  if [ -e "$db_file" ]; then
    chmod 0600 "$db_file"
  fi
done
find "${STAGING_DATA}/attachments" -type d -exec chmod 2750 {} +
find "${STAGING_DATA}/attachments" -type f -exec chmod 0640 {} +

if [ -n "$HERMES_USER" ]; then
  setfacl -m "u:${HERMES_USER}:x" "$STAGING_DATA"
  setfacl -R -m "u:${HERMES_USER}:rX" "${STAGING_DATA}/attachments"
  setfacl -d -m "u:${HERMES_USER}:rX" "${STAGING_DATA}/attachments"
fi

# 7. Atomically promote tightened STAGING_DATA into TALARIA_DATA_DIR and remove quarantine root.
if [ "$TARGET_PREEXISTED" -eq 1 ]; then
  rmdir "$TALARIA_DATA_DIR"
fi
mv "$STAGING_DATA" "$TALARIA_DATA_DIR"
PROMOTED_IN_THIS_RUN=1
rmdir "$STAGING_ROOT"
STAGING_ROOT=""

if [ "$MIGRATE_ONLY" -eq 1 ]; then
  MIGRATION_SUCCEEDED=1
  echo "Migration complete (--migrate-only): $TALARIA_DATA_DIR"
  echo "Backup archive: $BACKUP_ARCHIVE"
  exit 0
fi

# 8. Validate startup & /health readiness in an isolated container with NO published host port
#    so no client writes can arrive before readiness is confirmed.
PROBE_NAME="${CONTAINER_NAME}-probe-${TS}-$$"
PROBE_ARGS=(
  run -d --name "$PROBE_NAME"
  -v "${TALARIA_DATA_DIR}:/data"
  -e "TALARIA_TOKEN=${TALARIA_TOKEN}"
  -e "TALARIA_HOST_ATTACHMENTS_DIR=${TALARIA_DATA_DIR}/attachments"
  -e "HERMES_BASE_URL=${HERMES_BASE_URL}"
  -e "HERMES_API_KEY=${HERMES_API_KEY}"
)
if [ -n "$TALARIA_CONTAINER_USER" ]; then
  PROBE_ARGS+=(--user "$TALARIA_CONTAINER_USER")
fi
PROBE_ARGS+=("$IMAGE_NAME")

echo "Running isolated readiness probe container ($PROBE_NAME, no published host port)..."
PROBE_CONTAINER_ID="$(docker "${PROBE_ARGS[@]}")"
wait_for_container_ready "$PROBE_CONTAINER_ID" "Probe container $PROBE_NAME"
docker stop "$PROBE_CONTAINER_ID" >/dev/null
docker rm "$PROBE_CONTAINER_ID" >/dev/null
PROBE_CONTAINER_ID=""

# 9. Record pre-live data baseline, then switch live container while keeping original container & volume.
PRE_LIVE_SIGNATURE="$(compute_data_signature "$TALARIA_DATA_DIR")"

if [ "$CONTAINER_EXISTS" -eq 1 ]; then
  BACKUP_CONTAINER="${CONTAINER_NAME}-pre-migration-${TS}"
  echo "Preserving previous container as $BACKUP_CONTAINER..."
  docker rename "$CONTAINER_NAME" "$BACKUP_CONTAINER" >/dev/null
  CONTAINER_RENAMED=1
fi

DOCKER_ARGS=(
  run -d --name "$CONTAINER_NAME"
  -p "${TALARIA_PORT}:8765"
  -v "${TALARIA_DATA_DIR}:/data"
  -e "TALARIA_TOKEN=${TALARIA_TOKEN}"
  -e "TALARIA_HOST_ATTACHMENTS_DIR=${TALARIA_DATA_DIR}/attachments"
  -e "HERMES_BASE_URL=${HERMES_BASE_URL}"
  -e "HERMES_API_KEY=${HERMES_API_KEY}"
)
if [ -n "$TALARIA_CONTAINER_USER" ]; then
  DOCKER_ARGS+=(--user "$TALARIA_CONTAINER_USER")
fi
DOCKER_ARGS+=("$IMAGE_NAME")

echo "Starting recreated container $CONTAINER_NAME..."
NEW_CONTAINER_ID="$(docker "${DOCKER_ARGS[@]}")"
LIVE_PORT_PUBLISHED=1

echo "Waiting for live container $CONTAINER_NAME readiness (/health, timeout ${READY_TIMEOUT_SECONDS}s)..."
wait_for_container_ready "$NEW_CONTAINER_ID" "Recreated container $CONTAINER_NAME"

MIGRATION_SUCCEEDED=1
echo "Migration succeeded."
echo "  Data dir:       $TALARIA_DATA_DIR"
echo "  Backup archive: $BACKUP_ARCHIVE (mode 0600)"
if [ -n "$BACKUP_CONTAINER" ]; then
  echo "  Rollback container kept: $BACKUP_CONTAINER"
fi
echo "  Original volume kept:    $SOURCE_VOLUME"
echo "Verify chat history, attachment download, and Hermes host-side reads before removing the old container/volume."
