#!/usr/bin/env bash
# Nightly backup for Enterprise Knowledge Bot (Docker Compose stack).
#
# Saves to $KB_BACKUP_ROOT/<timestamp>/ (default /mnt/SG1T/backups/knowledge-bot):
#   chatdb.dump     pg_dump -Fc via `docker compose exec` (verified with pg_restore --list)
#   redis.rdb       Redis snapshot (token blacklist, session revocation, task owners)
#   chroma.tar.gz   ChromaDB data dir, taken while the container is paused (a few seconds)
#   data.tar.gz     App data: uploaded documents (local storage) + vectorstore dir
#   config/         .env (chmod 600) and docker-compose.yml
#   MANIFEST.txt    sizes + sha256, last line SUCCESS only if every step succeeded
# Keeps 7 days. Exits non-zero on any failure (the systemd unit then shows "failed").
set -euo pipefail
umask 077

PROJECT_ROOT="/home/hassan/Documents/Hassan/coding_projects/enterprise-knowledge-bot"
DATA_ROOT="${KB_DATA_ROOT:-/mnt/SG1T/docker-data/knowledge-bot}"
BACKUP_BASE="${KB_BACKUP_ROOT:-/mnt/SG1T/backups/knowledge-bot}"
KEEP_DAYS=7
DC=(docker compose --project-directory "$PROJECT_ROOT")

log() { echo "[$(date +%H:%M:%S)] $*"; }
die() { echo "ERROR: $*" >&2; exit 1; }

# Never write backups onto the root SSD by accident if the HDD is not mounted.
mountpoint -q /mnt/SG1T || die "/mnt/SG1T is not mounted"
for svc in db redis chromadb; do
  [ "$("${DC[@]}" ps --status running -q "$svc" | wc -l)" -eq 1 ] || die "service '$svc' is not running"
done

mkdir -p "$BACKUP_BASE"; chmod 700 "$BACKUP_BASE"
TS="$(date +%Y-%m-%d_%H%M%S)"
DEST="$BACKUP_BASE/$TS"
mkdir -p "$DEST/config"; chmod 700 "$DEST" "$DEST/config"
log "Backup -> $DEST"

# Chroma is paused (not stopped) so the 04:00 docker-cleanup prune can never remove it;
# the trap guarantees it is unpaused even if the script fails mid-way.
CHROMA_PAUSED=0
cleanup() { if [ "$CHROMA_PAUSED" -eq 1 ]; then "${DC[@]}" unpause chromadb >/dev/null 2>&1 || true; fi; }
trap cleanup EXIT

# 1. PostgreSQL
log "[1/5] pg_dump chatdb"
"${DC[@]}" exec -T db pg_dump -U postgres -Fc chatdb > "$DEST/chatdb.dump"
[ -s "$DEST/chatdb.dump" ] || die "chatdb.dump is empty"
"${DC[@]}" exec -T db pg_restore --list < "$DEST/chatdb.dump" > /dev/null || die "chatdb.dump is not a readable archive"
log "      chatdb.dump $(stat -c %s "$DEST/chatdb.dump") bytes (pg_restore --list OK)"

# 2. Redis (REDISCLI_AUTH is set inside the container; the root FS is read-only, /tmp is tmpfs)
log "[2/5] Redis snapshot"
"${DC[@]}" exec -T redis sh -c 'redis-cli --rdb /tmp/kb-backup.rdb >/dev/null && cat /tmp/kb-backup.rdb; rc=$?; rm -f /tmp/kb-backup.rdb; exit $rc' > "$DEST/redis.rdb"
[ "$(head -c 5 "$DEST/redis.rdb")" = "REDIS" ] || die "redis.rdb has no RDB header"
log "      redis.rdb $(stat -c %s "$DEST/redis.rdb") bytes"

# 3. ChromaDB (pause -> tar -> unpause)
log "[3/5] ChromaDB (pausing container)"
T0=$(date +%s)
"${DC[@]}" pause chromadb >/dev/null; CHROMA_PAUSED=1
tar -czf "$DEST/chroma.tar.gz" -C "$DATA_ROOT" chroma
"${DC[@]}" unpause chromadb >/dev/null; CHROMA_PAUSED=0
PAUSED_FOR=$(( $(date +%s) - T0 ))
tar -tzf "$DEST/chroma.tar.gz" > /dev/null || die "chroma.tar.gz failed integrity check"
log "      chroma.tar.gz $(stat -c %s "$DEST/chroma.tar.gz") bytes, Chroma paused ${PAUSED_FOR}s"

# 4. App data (uploaded documents in local storage + vectorstore dir)
log "[4/5] App data"
tar -czf "$DEST/data.tar.gz" -C "$DATA_ROOT" data
tar -tzf "$DEST/data.tar.gz" > /dev/null || die "data.tar.gz failed integrity check"
log "      data.tar.gz $(stat -c %s "$DEST/data.tar.gz") bytes"

# 5. Config
log "[5/5] Config"
install -m 600 "$PROJECT_ROOT/.env" "$DEST/config/.env"
install -m 600 "$PROJECT_ROOT/docker-compose.yml" "$DEST/config/docker-compose.yml"

# Manifest
{
  echo "# Enterprise Knowledge Bot backup  $TS"
  echo "# ChromaPausedSeconds: $PAUSED_FOR"
  (cd "$DEST" && find . -type f ! -name MANIFEST.txt -print0 | sort -z | xargs -0 sha256sum | sed 's|  \./|  |')
  echo "SUCCESS"
} > "$DEST/MANIFEST.txt"

# Retention: only directories directly under $BACKUP_BASE, never the one just made.
find "$BACKUP_BASE" -mindepth 1 -maxdepth 1 -type d -mtime +$((KEEP_DAYS - 1)) ! -path "$DEST" -print0 |
  while IFS= read -r -d '' old; do
    case "$old" in "$BACKUP_BASE"/20??-??-??_??????) log "Removing expired backup $old"; rm -rf -- "$old" ;; esac
  done

log "Done: $DEST ($(du -sh "$DEST" | cut -f1))"
