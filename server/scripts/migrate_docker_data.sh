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
#   TALARIA_TOKEN           Required unless --migrate-only is passed
#   HERMES_BASE_URL         Default: http://host.docker.internal:8642
#   HERMES_API_KEY          Required unless --migrate-only is passed

MIGRATE_ONLY=0
for arg in "$@"; do
  case "$arg" in
    --migrate-only) MIGRATE_ONLY=1 ;;
    -h|--help)
      sed -n '4,22p' "$0"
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
HERMES_BASE_URL="${HERMES_BASE_URL:-http://host.docker.internal:8642}"
TALARIA_TOKEN="${TALARIA_TOKEN:-}"
HERMES_API_KEY="${HERMES_API_KEY:-}"

STAGING_DIR=""
WAS_RUNNING=0
CONTAINER_EXISTS=0
CONTAINER_RENAMED=0
BACKUP_CONTAINER=""
TARGET_PREEXISTED=0

cleanup_on_error() {
  local exit_code=$?
  trap - EXIT ERR
  if [ -n "$STAGING_DIR" ] && [ -e "$STAGING_DIR" ]; then
    rm -rf "$STAGING_DIR" || true
  fi
  if [ "$CONTAINER_RENAMED" -eq 1 ] && [ -n "$BACKUP_CONTAINER" ]; then
    echo "Rolling back container rename: $BACKUP_CONTAINER -> $CONTAINER_NAME" >&2
    docker rm -f "$CONTAINER_NAME" >/dev/null 2>&1 || true
    docker rename "$BACKUP_CONTAINER" "$CONTAINER_NAME" >/dev/null 2>&1 || true
    CONTAINER_RENAMED=0
  fi
  if [ "$WAS_RUNNING" -eq 1 ] && [ "$CONTAINER_EXISTS" -eq 1 ]; then
    echo "Restarting original container $CONTAINER_NAME after failed migration..." >&2
    docker start "$CONTAINER_NAME" >/dev/null 2>&1 || true
  fi
  echo "Migration aborted (exit $exit_code). Original volume '$SOURCE_VOLUME' was not modified." >&2
  exit "$exit_code"
}

trap cleanup_on_error ERR

# 1. Pre-flight checks (before stopping old container or touching any data).
if [ "$MIGRATE_ONLY" -eq 0 ]; then
  if [ -z "$TALARIA_TOKEN" ] || [ -z "$HERMES_API_KEY" ]; then
    echo "ERROR: TALARIA_TOKEN and HERMES_API_KEY must be set (or pass --migrate-only)." >&2
    exit 1
  fi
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

PARENT_DIR="$(dirname "$TALARIA_DATA_DIR")"
if [ ! -d "$PARENT_DIR" ]; then
  mkdir -p -m 0755 "$PARENT_DIR"
fi

if docker inspect "$CONTAINER_NAME" >/dev/null 2>&1; then
  CONTAINER_EXISTS=1
  if [ "$(docker inspect -f '{{.State.Running}}' "$CONTAINER_NAME" 2>/dev/null || echo false)" = "true" ]; then
    WAS_RUNNING=1
  fi
fi

# 2. Stop existing container cleanly so SQLite WAL flushes with no concurrent writes.
if [ "$WAS_RUNNING" -eq 1 ]; then
  echo "Stopping existing container $CONTAINER_NAME..."
  docker stop "$CONTAINER_NAME" >/dev/null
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

# Verify backup archive contains talaria.db and is readable.
if ! tar tzf "$BACKUP_ARCHIVE" | grep -Eq '^(\./)?talaria\.db$'; then
  echo "ERROR: Backup archive verification failed (talaria.db missing in $BACKUP_ARCHIVE)." >&2
  exit 1
fi

# 4. Copy complete /data into an isolated staging directory (0700).
STAGING_DIR="${TALARIA_DATA_DIR}.staging.$$"
mkdir -m 0700 "$STAGING_DIR"

echo "Copying complete /data from '$SOURCE_VOLUME' to staging directory..."
docker run --rm \
  -v "${SOURCE_VOLUME}:/src:ro" \
  -v "${STAGING_DIR}:/dst" \
  alpine sh -c 'cp -a /src/. /dst/'
mkdir -p -m 0750 "${STAGING_DIR}/attachments"

# 5. Integrity verification: compare full SHA-256 manifest + SQLite PRAGMA integrity_check.
echo "Verifying migrated file manifest (SHA-256) and SQLite integrity..."
SRC_MANIFEST="$(docker run --rm -v "${SOURCE_VOLUME}:/src:ro" alpine sh -c 'cd /src && find . -type f | LC_ALL=C sort | while IFS= read -r f; do sha256sum "$f"; done')"
DST_MANIFEST="$(docker run --rm -v "${STAGING_DIR}:/dst:ro" alpine sh -c 'cd /dst && find . -type f | LC_ALL=C sort | while IFS= read -r f; do sha256sum "$f"; done')"

if [ -z "$SRC_MANIFEST" ] || [ "$SRC_MANIFEST" != "$DST_MANIFEST" ]; then
  echo "ERROR: File manifest mismatch between source volume and staging directory." >&2
  exit 1
fi

DB_CHECK="$(docker run --rm -v "${STAGING_DIR}:/dst" "$IMAGE_NAME" python -c 'import sqlite3; c=sqlite3.connect("/dst/talaria.db"); print(c.execute("PRAGMA integrity_check").fetchone()[0]); c.close()')"
if [ "$DB_CHECK" != "ok" ]; then
  echo "ERROR: SQLite integrity check failed: $DB_CHECK" >&2
  exit 1
fi

# 6. Apply ownership & least-privilege permissions before promotion.
#    - Data dir: 0750 (owner rwx, Hermes group rx for traversal, others ---)
#    - SQLite files: 0600 (owner rw only; Hermes & unrelated users cannot read chat DB)
#    - Attachments dir: 2750 (setgid so future uploads inherit group; others ---)
#    - Attachment files: 0640 (owner rw, Hermes group r, others ---)
if [ -n "$TALARIA_CONTAINER_USER" ] && [ "$(id -u)" -eq 0 ]; then
  chown -R "$TALARIA_CONTAINER_USER" "$STAGING_DIR"
fi

if [ -n "$HERMES_GROUP" ]; then
  chgrp "$HERMES_GROUP" "$STAGING_DIR"
  chgrp -R "$HERMES_GROUP" "${STAGING_DIR}/attachments"
fi

chmod 0750 "$STAGING_DIR"
for db_file in "${STAGING_DIR}/talaria.db" "${STAGING_DIR}/talaria.db-wal" "${STAGING_DIR}/talaria.db-shm"; do
  if [ -e "$db_file" ]; then
    chmod 0600 "$db_file"
  fi
done
find "${STAGING_DIR}/attachments" -type d -exec chmod 2750 {} +
find "${STAGING_DIR}/attachments" -type f -exec chmod 0640 {} +

if [ -n "$HERMES_USER" ]; then
  if ! command -v setfacl >/dev/null 2>&1; then
    echo "ERROR: HERMES_USER is set but setfacl is not available; use HERMES_GROUP or install acl tools." >&2
    exit 1
  fi
  setfacl -m "u:${HERMES_USER}:x" "$STAGING_DIR"
  setfacl -R -m "u:${HERMES_USER}:rX" "${STAGING_DIR}/attachments"
  setfacl -d -m "u:${HERMES_USER}:rX" "${STAGING_DIR}/attachments"
fi

# 7. Atomically promote staged directory into TALARIA_DATA_DIR.
if [ "$TARGET_PREEXISTED" -eq 1 ]; then
  rmdir "$TALARIA_DATA_DIR"
fi
mv "$STAGING_DIR" "$TALARIA_DATA_DIR"
STAGING_DIR=""

if [ "$MIGRATE_ONLY" -eq 1 ]; then
  trap - ERR
  echo "Migration complete (--migrate-only): $TALARIA_DATA_DIR"
  echo "Backup archive: $BACKUP_ARCHIVE"
  exit 0
fi

# 8. Switch container while keeping original container (renamed) and original volume for rollback.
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
docker "${DOCKER_ARGS[@]}" >/dev/null

trap - ERR
echo "Migration succeeded."
echo "  Data dir:       $TALARIA_DATA_DIR"
echo "  Backup archive: $BACKUP_ARCHIVE (mode 0600)"
if [ -n "$BACKUP_CONTAINER" ]; then
  echo "  Rollback container kept: $BACKUP_CONTAINER"
fi
echo "  Original volume kept:    $SOURCE_VOLUME"
echo "Verify chat history, attachment download, and Hermes host-side reads before removing the old container/volume."
