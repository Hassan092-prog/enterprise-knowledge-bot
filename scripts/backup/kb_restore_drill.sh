#!/usr/bin/env bash
# Non-destructive restore drill for Enterprise Knowledge Bot (Docker Compose stack).
#
# Checks one backup made by kb_backup.sh:
#   1. MANIFEST.txt ends with SUCCESS and every SHA-256 matches
#   2. chatdb.dump restores into a SCRATCH database; row counts compared with live chatdb
#   3. redis.rdb passes redis-check-rdb (run inside the redis container)
#   4. data.tar.gz (uploaded documents) unpacks; file count and bytes compared with live data
#   5. chroma.tar.gz unpacks; SQLite integrity_check, embeddings count compared with live ChromaDB
#
# NEVER writes to the live 'chatdb' database or the live data folders. The scratch database
# and the temporary work folder are removed on exit.
#
# Usage: kb_restore_drill.sh <backup_dir> [scratch_db]
#   e.g. kb_restore_drill.sh "$(ls -1dt /mnt/SG1T/backups/knowledge-bot/20*/ | head -n1)"
set -euo pipefail

if [ "$#" -lt 1 ]; then
  echo "Usage: $0 <backup_dir> [scratch_db]" >&2
  exit 1
fi

BACKUP_DIR="${1%/}"
TARGET_DB="${2:-kb_restore_drill}"
PROJECT_ROOT="/home/hassan/Documents/Hassan/coding_projects/enterprise-knowledge-bot"
DATA_ROOT="${KB_DATA_ROOT:-/mnt/SG1T/docker-data/knowledge-bot}"
DC=(docker compose --project-directory "$PROJECT_ROOT")

# Safety guards
case "$TARGET_DB" in
  chatdb|postgres|template0|template1)
    echo "FATAL: Refusing to restore into '$TARGET_DB'. Use a scratch database name." >&2
    exit 1 ;;
esac
if ! [[ "$TARGET_DB" =~ ^[a-z_][a-z0-9_]*$ ]]; then
  echo "FATAL: Scratch database name must be lowercase letters, digits and underscores." >&2
  exit 1
fi
if [ ! -d "$BACKUP_DIR" ]; then
  echo "FATAL: Backup directory not found: $BACKUP_DIR" >&2
  exit 1
fi
for svc in db redis chromadb backend; do
  [ "$("${DC[@]}" ps --status running -q "$svc" | wc -l)" -eq 1 ] || { echo "FATAL: service '$svc' is not running" >&2; exit 1; }
done

WORK_DIR="$(mktemp -d /tmp/kb-restore-drill.XXXXXX)"

psql_db() {  # psql_db <database> <sql>
  "${DC[@]}" exec -T db psql -U postgres -d "$1" -v ON_ERROR_STOP=1 -tAc "$2"
}

cleanup() {
  rm -rf "$WORK_DIR"
  psql_db postgres "DROP DATABASE IF EXISTS \"$TARGET_DB\";" >/dev/null 2>&1 || true
}
trap cleanup EXIT

OVERALL_FAIL=0
declare -a RESULTS=()
record_result() {  # record_result <name> <PASSED|FAILED> <reason>
  RESULTS+=("$1|$2|$3")
  [ "$2" = "PASSED" ] || OVERALL_FAIL=1
}

echo "======================================================================"
echo "ENTERPRISE KNOWLEDGE BOT - NON-DESTRUCTIVE RESTORE DRILL"
echo "Backup Dir : $BACKUP_DIR"
echo "Target DB  : $TARGET_DB (scratch)"
echo "Work Dir   : $WORK_DIR"
echo "======================================================================"

# 1. MANIFEST
echo ""
echo "[Check 1/5] Verifying MANIFEST.txt & SHA256 checksums..."
MANIFEST="$BACKUP_DIR/MANIFEST.txt"
if [ ! -f "$MANIFEST" ]; then
  record_result "MANIFEST" "FAILED" "MANIFEST.txt missing"
elif [ "$(tail -n 1 "$MANIFEST")" != "SUCCESS" ]; then
  record_result "MANIFEST" "FAILED" "MANIFEST.txt does not end with SUCCESS"
elif (cd "$BACKUP_DIR" && grep -E '^[0-9a-f]{64}  ' MANIFEST.txt | sha256sum -c --quiet -); then
  record_result "MANIFEST" "PASSED" "All $(grep -cE '^[0-9a-f]{64}  ' "$MANIFEST") files verified with SHA256 + SUCCESS footer"
else
  record_result "MANIFEST" "FAILED" "SHA256 checksum mismatch in MANIFEST.txt"
fi

# 2. Postgres: restore into scratch DB, compare row counts of every live table
echo ""
echo "[Check 2/5] Restoring chatdb.dump into scratch DB '$TARGET_DB' & comparing row counts..."
if [ ! -s "$BACKUP_DIR/chatdb.dump" ]; then
  record_result "POSTGRES" "FAILED" "chatdb.dump missing or empty"
else
  psql_db postgres "DROP DATABASE IF EXISTS \"$TARGET_DB\";" >/dev/null
  psql_db postgres "CREATE DATABASE \"$TARGET_DB\";" >/dev/null
  if ! "${DC[@]}" exec -T db pg_restore -U postgres -d "$TARGET_DB" --no-owner --exit-on-error < "$BACKUP_DIR/chatdb.dump"; then
    record_result "POSTGRES" "FAILED" "pg_restore into $TARGET_DB failed"
  else
    # Tables that grow with normal use; a small difference since the backup is expected.
    DRIFT_OK=" chat_messages chat_sessions activity_logs access_requests "
    printf "%-22s | %-12s | %-12s | %-20s\n" "Table" "Live(chatdb)" "Restored" "Status"
    printf "%-22s-+-%-12s-+-%-12s-+-%-20s\n" "----------------------" "------------" "------------" "--------------------"
    PG_MISMATCH=0
    PG_DRIFT_NOTE=""
    for tbl in $(psql_db chatdb "SELECT tablename FROM pg_tables WHERE schemaname='public' ORDER BY 1;"); do
      LIVE_CNT="$(psql_db chatdb "SELECT count(*) FROM \"$tbl\";")"
      if [ "$(psql_db "$TARGET_DB" "SELECT to_regclass('public.\"$tbl\"') IS NOT NULL;")" != "t" ]; then
        printf "%-22s | %-12s | %-12s | %-20s\n" "$tbl" "$LIVE_CNT" "-" "MISSING (new table?)"
        PG_MISMATCH=1
        continue
      fi
      REST_CNT="$(psql_db "$TARGET_DB" "SELECT count(*) FROM \"$tbl\";")"
      if [ "$LIVE_CNT" = "$REST_CNT" ]; then
        STATUS_STR="MATCH"
      elif [[ "$DRIFT_OK" == *" $tbl "* ]] && [ "$(( LIVE_CNT - REST_CNT ))" -ge 0 ] && [ "$(( LIVE_CNT - REST_CNT ))" -le 50 ]; then
        STATUS_STR="DRIFT (+$(( LIVE_CNT - REST_CNT )))"
        PG_DRIFT_NOTE="${PG_DRIFT_NOTE:+$PG_DRIFT_NOTE, }$tbl +$(( LIVE_CNT - REST_CNT ))"
      else
        STATUS_STR="MISMATCH"
        PG_MISMATCH=1
      fi
      printf "%-22s | %-12s | %-12s | %-20s\n" "$tbl" "$LIVE_CNT" "$REST_CNT" "$STATUS_STR"
    done
    if [ "$PG_MISMATCH" -eq 0 ]; then
      record_result "POSTGRES" "PASSED" "pg_restore + row counts verified${PG_DRIFT_NOTE:+ (live use since backup: $PG_DRIFT_NOTE)}"
    else
      record_result "POSTGRES" "FAILED" "Row count mismatch between chatdb and $TARGET_DB"
    fi
  fi
  psql_db postgres "DROP DATABASE IF EXISTS \"$TARGET_DB\";" >/dev/null
fi

# 3. Redis: redis-check-rdb inside the redis container (its /tmp is a tmpfs)
echo ""
echo "[Check 3/5] Validating Redis RDB snapshot with redis-check-rdb..."
if [ ! -s "$BACKUP_DIR/redis.rdb" ]; then
  record_result "REDIS" "FAILED" "redis.rdb missing or empty"
else
  RDB_OUT="$("${DC[@]}" exec -T redis sh -c 'cat > /tmp/kb-drill.rdb && redis-check-rdb /tmp/kb-drill.rdb; rc=$?; rm -f /tmp/kb-drill.rdb; exit $rc' < "$BACKUP_DIR/redis.rdb" 2>&1 || true)"
  echo "$RDB_OUT"
  if echo "$RDB_OUT" | grep -q "RDB looks OK"; then
    KEYS_INFO="$(echo "$RDB_OUT" | grep -o '[0-9]* keys read' | head -n1)"
    record_result "REDIS" "PASSED" "redis-check-rdb passed${KEYS_INFO:+ ($KEYS_INFO)}"
  else
    record_result "REDIS" "FAILED" "redis-check-rdb failed validation"
  fi
fi

# 4. App data (uploaded documents): unpack and compare with the live data folder
echo ""
echo "[Check 4/5] Extracting data.tar.gz & comparing file count and bytes with live data..."
count_files() { find "$1" -type f | wc -l; }
count_bytes() { find "$1" -type f -printf '%s\n' | awk '{s+=$1} END {print s+0}'; }
if [ ! -f "$BACKUP_DIR/data.tar.gz" ]; then
  record_result "DATA" "FAILED" "data.tar.gz missing"
elif ! tar -xzf "$BACKUP_DIR/data.tar.gz" -C "$WORK_DIR"; then
  record_result "DATA" "FAILED" "data.tar.gz could not be extracted"
else
  LIVE_CNT="$(count_files "$DATA_ROOT/data")"; LIVE_BYTES="$(count_bytes "$DATA_ROOT/data")"
  REST_CNT="$(count_files "$WORK_DIR/data")"; REST_BYTES="$(count_bytes "$WORK_DIR/data")"
  echo "  Live data    : $LIVE_CNT files, $LIVE_BYTES bytes"
  echo "  Restored data: $REST_CNT files, $REST_BYTES bytes"
  if [ "$LIVE_CNT" = "$REST_CNT" ] && [ "$LIVE_BYTES" = "$REST_BYTES" ]; then
    record_result "DATA" "PASSED" "Exact match ($REST_CNT files, $REST_BYTES bytes)"
  else
    record_result "DATA" "FAILED" "Differs from live: live=($LIVE_CNT files, $LIVE_BYTES B) restored=($REST_CNT files, $REST_BYTES B). Uploads or deletes since the backup also cause this."
  fi
  rm -rf "$WORK_DIR/data"
fi

# 5. ChromaDB: SQLite integrity + embeddings count vs live ChromaDB (asked through the backend container)
echo ""
echo "[Check 5/5] Extracting chroma.tar.gz, running SQLite integrity_check & comparing count..."
if [ ! -f "$BACKUP_DIR/chroma.tar.gz" ]; then
  record_result "CHROMA" "FAILED" "chroma.tar.gz missing"
elif ! tar -xzf "$BACKUP_DIR/chroma.tar.gz" -C "$WORK_DIR"; then
  record_result "CHROMA" "FAILED" "chroma.tar.gz could not be extracted"
elif [ ! -f "$WORK_DIR/chroma/chroma.sqlite3" ]; then
  record_result "CHROMA" "FAILED" "chroma.sqlite3 missing in archive"
else
  BACKUP_CHECK="$(python3 -c '
import sqlite3, sys
conn = sqlite3.connect(f"file:{sys.argv[1]}?mode=ro", uri=True)
print(conn.execute("PRAGMA integrity_check;").fetchone()[0], conn.execute("SELECT count(*) FROM embeddings;").fetchone()[0])
' "$WORK_DIR/chroma/chroma.sqlite3")"
  INTEGRITY="${BACKUP_CHECK% *}"; EMB_CNT="${BACKUP_CHECK#* }"
  LIVE_VEC_CNT="$("${DC[@]}" exec -T backend python -c '
import json, urllib.request
base = "http://chromadb:8000/api/v1/collections"
cols = json.loads(urllib.request.urlopen(base, timeout=10).read())
total = 0
for col in cols:
    total += int(urllib.request.urlopen(base + "/" + col["id"] + "/count", timeout=10).read())
print(total)
' 2>/dev/null || echo "?")"
  echo "  SQLite PRAGMA integrity_check: $INTEGRITY"
  echo "  Backup embeddings row count  : $EMB_CNT"
  echo "  Live ChromaDB vector count   : $LIVE_VEC_CNT"
  if [ "$INTEGRITY" = "ok" ] && [ "$EMB_CNT" = "$LIVE_VEC_CNT" ]; then
    record_result "CHROMA" "PASSED" "integrity_check=ok, embeddings=$EMB_CNT matches live=$LIVE_VEC_CNT"
  else
    record_result "CHROMA" "FAILED" "integrity=$INTEGRITY, backup=$EMB_CNT, live=$LIVE_VEC_CNT (uploads or deletes since the backup also change the count)"
  fi
fi

echo ""
echo "======================================================================"
for entry in "${RESULTS[@]}"; do
  IFS='|' read -r cname cstatus creason <<< "$entry"
  printf "  %-10s : %-6s (%s)\n" "$cname" "$cstatus" "$creason"
done
echo "----------------------------------------------------------------------"
if [ "$OVERALL_FAIL" -eq 0 ]; then
  echo "RESTORE DRILL PASSED"
  echo "======================================================================"
  exit 0
else
  echo "RESTORE DRILL FAILED"
  echo "======================================================================"
  exit 1
fi
