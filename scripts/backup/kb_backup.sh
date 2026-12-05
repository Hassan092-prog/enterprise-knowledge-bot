#!/usr/bin/env bash
set -euo pipefail
umask 077

# Nightly backup script for Enterprise Knowledge Bot (Native Linux + Postgres container)
# Backs up PostgreSQL (chatdb), Redis RDB, MinIO data, ChromaDB data, and runtime configs.

PROJECT_ROOT="/home/hassan/Documents/Hassan/coding_projects/enterprise-knowledge-bot"
KB_DIR="$PROJECT_ROOT/knowledge-bot"
MINIO_DATA_DIR="$KB_DIR/minio_data"
CHROMA_DATA_DIR="$KB_DIR/chroma_data"
ENV_FILE="$KB_DIR/.env.production"
NGINX_SITE="/etc/nginx/sites-available/knowledge.alphalabs.nurexia.co"
SYSTEMD_USER_DIR="$HOME/.config/systemd/user"
PG_CONTAINER="${KB_PG_CONTAINER:-knowledge-bot-db}"
PG_DB="chatdb"
PG_USER="postgres"
CHROMA_URL="http://127.0.0.1:8001/api/v1/heartbeat"

BACKUP_BASE="${KB_BACKUP_ROOT:-$HOME/backups/knowledge-bot}"
mkdir -p "$BACKUP_BASE"
chmod 700 "$BACKUP_BASE"

TS="$(date +%Y-%m-%d_%H%M)"
BACKUP_DIR="$BACKUP_BASE/$TS"
if [ -e "$BACKUP_DIR" ]; then
  TS="$(date +%Y-%m-%d_%H%M%S)"
  BACKUP_DIR="$BACKUP_BASE/$TS"
fi
mkdir -p "$BACKUP_DIR" "$BACKUP_DIR/config"
chmod 700 "$BACKUP_DIR" "$BACKUP_DIR/config"

echo "=== Enterprise Knowledge Bot Nightly Backup ($TS) ==="
echo "Target directory: $BACKUP_DIR"

# Verify ~/.pgpass exists with strict 600 permissions (no credentials stored in this script)
if [ ! -f "$HOME/.pgpass" ]; then
  echo "ERROR: $HOME/.pgpass is missing. Configure 127.0.0.1:5433:chatdb:postgres entry first." >&2
  exit 1
fi
chmod 600 "$HOME/.pgpass"

CHROMA_STOPPED=0
restart_chroma_on_exit() {
  if [ "$CHROMA_STOPPED" -eq 1 ]; then
    echo "Cleanup trap: ensuring knowledge-bot-chroma is restarted..."
    systemctl --user start knowledge-bot-chroma || true
    CHROMA_STOPPED=0
  fi
}
trap restart_chroma_on_exit EXIT

# 1. PostgreSQL backup (custom format dump via knowledge-bot-db container pg_dump >= 15)
echo "[1/6] Backing up PostgreSQL database '$PG_DB'..."
PG_VER="$(docker exec "$PG_CONTAINER" pg_dump --version | awk '{print $3}' | cut -d. -f1)"
if [ -z "$PG_VER" ] || [ "$PG_VER" -lt 15 ]; then
  echo "ERROR: Incompatible pg_dump major version ('$PG_VER', expected >= 15)." >&2
  exit 1
fi
docker exec "$PG_CONTAINER" pg_dump -U "$PG_USER" -Fc "$PG_DB" > "$BACKUP_DIR/chatdb.dump"
if [ ! -s "$BACKUP_DIR/chatdb.dump" ]; then
  echo "ERROR: chatdb.dump is empty." >&2
  exit 1
fi
echo "  -> chatdb.dump created ($(stat -c '%s' "$BACKUP_DIR/chatdb.dump") bytes)"

# 2. Redis backup (token blacklist, revocation state, task-owner records)
echo "[2/6] Backing up Redis RDB..."
REDIS_DIR="$(redis-cli CONFIG GET dir | tail -n 1)"
REDIS_FILE="$(redis-cli CONFIG GET dbfilename | tail -n 1)"
REDIS_RDB_PATH="${REDIS_DIR%/}/$REDIS_FILE"

if [ -r "$REDIS_RDB_PATH" ]; then
  PREV_SAVE="$(redis-cli LASTSAVE)"
  redis-cli BGSAVE >/dev/null
  WAIT_SECS=0
  while [ "$WAIT_SECS" -lt 60 ]; do
    CURR_SAVE="$(redis-cli LASTSAVE)"
    if [ "$CURR_SAVE" != "$PREV_SAVE" ]; then
      break
    fi
    sleep 1
    WAIT_SECS=$((WAIT_SECS + 1))
  done
  if [ "$(redis-cli LASTSAVE)" = "$PREV_SAVE" ]; then
    echo "ERROR: Redis BGSAVE did not complete within 60s." >&2
    exit 1
  fi
  cp "$REDIS_RDB_PATH" "$BACKUP_DIR/redis.rdb"
else
  # /var/lib/redis/dump.rdb is owned by redis:redis (0750); stream live RDB snapshot via Redis protocol
  redis-cli --rdb "$BACKUP_DIR/redis.rdb"
fi
if [ ! -s "$BACKUP_DIR/redis.rdb" ]; then
  echo "ERROR: redis.rdb is empty." >&2
  exit 1
fi
echo "  -> redis.rdb created ($(stat -c '%s' "$BACKUP_DIR/redis.rdb") bytes)"

# 3. MinIO data backup
echo "[3/6] Backing up MinIO data directory..."
if command -v mc >/dev/null 2>&1 && mc alias list kb-minio >/dev/null 2>&1; then
  mkdir -p "$BACKUP_DIR/minio"
  mc mirror --quiet kb-minio "$BACKUP_DIR/minio/"
else
  tar -czf "$BACKUP_DIR/minio.tar.gz" -C "$(dirname "$MINIO_DATA_DIR")" "$(basename "$MINIO_DATA_DIR")"
  echo "  -> minio.tar.gz created ($(stat -c '%s' "$BACKUP_DIR/minio.tar.gz") bytes)"
fi

# 4. ChromaDB backup (consistent snapshot with brief stop/start + trap safety)
echo "[4/6] Backing up ChromaDB vector store (briefly stopping knowledge-bot-chroma)..."
CHROMA_T0="$(date +%s)"
systemctl --user stop knowledge-bot-chroma
CHROMA_STOPPED=1

tar -czf "$BACKUP_DIR/chroma.tar.gz" -C "$(dirname "$CHROMA_DATA_DIR")" "$(basename "$CHROMA_DATA_DIR")"

systemctl --user start knowledge-bot-chroma
CHROMA_STOPPED=0

HB_WAIT=0
HB_OK=0
while [ "$HB_WAIT" -lt 60 ]; do
  if curl -fsS "$CHROMA_URL" >/dev/null 2>&1; then
    HB_OK=1
    break
  fi
  sleep 1
  HB_WAIT=$((HB_WAIT + 1))
done
CHROMA_T1="$(date +%s)"
CHROMA_DOWNTIME=$((CHROMA_T1 - CHROMA_T0))

if [ "$HB_OK" -ne 1 ]; then
  echo "ERROR: ChromaDB heartbeat failed to recover within 60s after restart." >&2
  exit 1
fi
echo "  -> chroma.tar.gz created ($(stat -c '%s' "$BACKUP_DIR/chroma.tar.gz") bytes); ChromaDB downtime: ${CHROMA_DOWNTIME}s"

# 5. Runtime configuration backup (read-only copies)
echo "[5/6] Backing up runtime configuration files..."
cp "$ENV_FILE" "$BACKUP_DIR/config/.env.production"
chmod 600 "$BACKUP_DIR/config/.env.production"
cp "$SYSTEMD_USER_DIR"/knowledge-bot-*.service "$BACKUP_DIR/config/"
if [ -r "$NGINX_SITE" ]; then
  cp "$NGINX_SITE" "$BACKUP_DIR/config/knowledge.alphalabs.nurexia.co.nginx"
fi
echo "  -> config files copied to $BACKUP_DIR/config/"

# 6. Build MANIFEST.txt with byte sizes and sha256 checksums
echo "[6/6] Writing MANIFEST.txt..."
MANIFEST="$BACKUP_DIR/MANIFEST.txt"
{
  echo "# Enterprise Knowledge Bot Backup Manifest"
  echo "# Timestamp: $TS"
  echo "# ChromaDowntimeSeconds: $CHROMA_DOWNTIME"
  echo "# Sizes (bytes  relative_path):"
  (cd "$BACKUP_DIR" && find . -type f ! -name "MANIFEST.txt" | sort | while read -r f; do
    printf "%12s  %s\n" "$(stat -c '%s' "$f")" "${f#./}"
  done)
  echo "# SHA256SUMS:"
  (cd "$BACKUP_DIR" && find . -type f ! -name "MANIFEST.txt" -print0 | sort -z | sed -z 's|^\./||' | xargs -0 -r sha256sum)
  echo "SUCCESS"
} > "$MANIFEST"

# 7. Enforce 7-day retention strictly inside $BACKUP_BASE, never deleting the newest directory
echo "[Retention] Pruning backup directories older than 7 days under $BACKUP_BASE..."
NEWEST_DIR="$(ls -1dt "$BACKUP_BASE"/*/ 2>/dev/null | head -n 1 | sed 's:/*$::' || true)"
while IFS= read -r old_dir; do
  [ -n "$old_dir" ] || continue
  if [ "$old_dir" = "$BACKUP_DIR" ] || [ "$old_dir" = "$NEWEST_DIR" ]; then
    continue
  fi
  case "$old_dir" in
    "$BACKUP_BASE"/*)
      echo "  -> Removing expired backup: $old_dir"
      rm -rf "$old_dir"
      ;;
  esac
done < <(find "$BACKUP_BASE" -maxdepth 1 -mindepth 1 -type d -mtime +7)

echo "=== Backup completed successfully: $BACKUP_DIR ==="
