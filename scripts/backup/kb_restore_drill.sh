#!/usr/bin/env bash
set -euo pipefail

# Non-destructive backup verification & restore drill for Enterprise Knowledge Bot.
# NEVER writes to or modifies the live 'chatdb' database.

if [ "$#" -lt 1 ]; then
  echo "Usage: $0 <backup_dir> [target_scratch_db]" >&2
  exit 1
fi

BACKUP_DIR="${1%/}"
TARGET_DB="${2:-kb_restore_drill}"
WORK_DIR="/tmp/kb-restore-drill"

PROJECT_ROOT="/home/hassan/Documents/Hassan/coding_projects/enterprise-knowledge-bot"
KB_DIR="$PROJECT_ROOT/knowledge-bot"
LIVE_MINIO_DIR="$KB_DIR/minio_data"
PY_BIN="$KB_DIR/venv/bin/python"
PG_CONTAINER="${KB_PG_CONTAINER:-knowledge-bot-db}"
CHROMA_API="http://127.0.0.1:8001/api/v1/collections"

# Safety guards
if [ "$TARGET_DB" = "chatdb" ]; then
  echo "FATAL: Refusing to restore into live database 'chatdb'." >&2
  exit 1
fi
if [ ! -d "$BACKUP_DIR" ]; then
  echo "FATAL: Backup directory not found: $BACKUP_DIR" >&2
  exit 1
fi

cleanup() {
  rm -rf "$WORK_DIR"
  docker exec "$PG_CONTAINER" psql -U postgres -d postgres -c "DROP DATABASE IF EXISTS \"$TARGET_DB\";" >/dev/null 2>&1 || true
}
trap cleanup EXIT

rm -rf "$WORK_DIR"
mkdir -p "$WORK_DIR"

OVERALL_FAIL=0
declare -a RESULTS=()

record_result() {
  local name="$1"
  local status="$2"
  local reason="$3"
  RESULTS+=("$name|$status|$reason")
  if [ "$status" != "PASSED" ]; then
    OVERALL_FAIL=1
  fi
}

echo "======================================================================"
echo "ENTERPRISE KNOWLEDGE BOT - NON-DESTRUCTIVE RESTORE DRILL"
echo "Backup Dir : $BACKUP_DIR"
echo "Target DB  : $TARGET_DB (scratch)"
echo "Work Dir   : $WORK_DIR"
echo "======================================================================"

# 5. Verify MANIFEST sha256 sums
echo ""
echo "[Check 1/5] Verifying MANIFEST.txt & SHA256 checksums..."
MANIFEST="$BACKUP_DIR/MANIFEST.txt"
if [ ! -f "$MANIFEST" ]; then
  record_result "MANIFEST" "FAILED" "MANIFEST.txt missing"
elif [ "$(tail -n 1 "$MANIFEST")" != "SUCCESS" ]; then
  record_result "MANIFEST" "FAILED" "MANIFEST.txt does not end with SUCCESS"
else
  if (cd "$BACKUP_DIR" && grep -E '^[0-9a-f]{64}  ' MANIFEST.txt | sha256sum -c --quiet -); then
    FILE_CNT="$(grep -cE '^[0-9a-f]{64}  ' "$MANIFEST")"
    record_result "MANIFEST" "PASSED" "All $FILE_CNT files verified with SHA256 + SUCCESS footer"
  else
    record_result "MANIFEST" "FAILED" "SHA256 checksum mismatch in MANIFEST.txt"
  fi
fi

# 1. Postgres restore & row-count comparison
echo ""
echo "[Check 2/5] Restoring chatdb.dump into scratch DB '$TARGET_DB' & comparing row counts..."
if [ ! -s "$BACKUP_DIR/chatdb.dump" ]; then
  record_result "POSTGRES" "FAILED" "chatdb.dump missing or empty"
else
  docker exec "$PG_CONTAINER" psql -U postgres -d postgres -c "DROP DATABASE IF EXISTS \"$TARGET_DB\";" >/dev/null
  docker exec "$PG_CONTAINER" psql -U postgres -d postgres -c "CREATE DATABASE \"$TARGET_DB\";" >/dev/null
  docker exec -i "$PG_CONTAINER" pg_restore -U postgres -d "$TARGET_DB" --no-owner < "$BACKUP_DIR/chatdb.dump"

  TABLES=(
    tenants
    users
    chat_sessions
    chat_messages
    document_metadata
    knowledge_nodes
    knowledge_edges
    tenant_usage
    tenant_sso_configs
  )

  printf "%-22s | %-12s | %-12s | %-20s\n" "Table" "Live(chatdb)" "Restored" "Status"
  printf "%-22s-+-%-12s-+-%-12s-+-%-20s\n" "----------------------" "------------" "------------" "--------------------"

  PG_MISMATCH=0
  PG_DRIFT_NOTE=""
  for tbl in "${TABLES[@]}"; do
    EXISTS_LIVE="$(docker exec "$PG_CONTAINER" psql -U postgres -d chatdb -tAc "SELECT to_regclass('public.$tbl') IS NOT NULL;")"
    if [ "$EXISTS_LIVE" != "t" ]; then
      printf "%-22s | %-12s | %-12s | %-20s\n" "$tbl" "N/A" "N/A" "SKIP (not in schema)"
      continue
    fi
    LIVE_CNT="$(docker exec "$PG_CONTAINER" psql -U postgres -d chatdb -tAc "SELECT count(*) FROM \"$tbl\";")"
    REST_CNT="$(docker exec "$PG_CONTAINER" psql -U postgres -d "$TARGET_DB" -tAc "SELECT count(*) FROM \"$tbl\";")"
    if [ "$LIVE_CNT" = "$REST_CNT" ]; then
      STATUS_STR="MATCH"
    elif [ "$tbl" = "chat_messages" ] || [ "$tbl" = "tenant_usage" ]; then
      DIFF=$((LIVE_CNT - REST_CNT))
      if [ "${DIFF#-}" -le 10 ]; then
        STATUS_STR="DRIFT (${DIFF})"
        PG_DRIFT_NOTE="minor live traffic drift on $tbl ($LIVE_CNT vs $REST_CNT)"
      else
        STATUS_STR="MISMATCH"
        PG_MISMATCH=1
      fi
    else
      STATUS_STR="MISMATCH"
      PG_MISMATCH=1
    fi
    printf "%-22s | %-12s | %-12s | %-20s\n" "$tbl" "$LIVE_CNT" "$REST_CNT" "$STATUS_STR"
  done

  docker exec "$PG_CONTAINER" psql -U postgres -d postgres -c "DROP DATABASE IF EXISTS \"$TARGET_DB\";" >/dev/null
  if [ "$PG_MISMATCH" -eq 0 ]; then
    record_result "POSTGRES" "PASSED" "pg_restore + row counts verified${PG_DRIFT_NOTE:+ ($PG_DRIFT_NOTE)}"
  else
    record_result "POSTGRES" "FAILED" "Row count mismatch between chatdb and $TARGET_DB"
  fi
fi

# 2. Redis RDB check
echo ""
echo "[Check 3/5] Validating Redis RDB snapshot with redis-check-rdb..."
if [ ! -s "$BACKUP_DIR/redis.rdb" ]; then
  record_result "REDIS" "FAILED" "redis.rdb missing or empty"
else
  RDB_OUT="$(redis-check-rdb "$BACKUP_DIR/redis.rdb" 2>&1 || true)"
  echo "$RDB_OUT"
  if echo "$RDB_OUT" | grep -q "RDB looks OK"; then
    KEYS_INFO="$(echo "$RDB_OUT" | grep "keys read" | sed 's/\[info\] //')"
    record_result "REDIS" "PASSED" "redis-check-rdb passed ($KEYS_INFO)"
  else
    record_result "REDIS" "FAILED" "redis-check-rdb failed validation"
  fi
fi

# 3. MinIO object/file comparison
echo ""
echo "[Check 4/5] Extracting MinIO backup & comparing file count and bytes..."
LIVE_MINIO_CNT="$(find "$LIVE_MINIO_DIR" -type f ! -path '*/.minio.sys/*' | wc -l)"
LIVE_MINIO_BYTES="$(find "$LIVE_MINIO_DIR" -type f ! -path '*/.minio.sys/*' -exec stat -c '%s' {} + | awk '{s+=$1} END {print s+0}')"

if [ -f "$BACKUP_DIR/minio.tar.gz" ]; then
  mkdir -p "$WORK_DIR/minio"
  tar -xzf "$BACKUP_DIR/minio.tar.gz" -C "$WORK_DIR/minio"
  REST_MINIO_DIR="$WORK_DIR/minio/minio_data"
  REST_MINIO_CNT="$(find "$REST_MINIO_DIR" -type f ! -path '*/.minio.sys/*' | wc -l)"
  REST_MINIO_BYTES="$(find "$REST_MINIO_DIR" -type f ! -path '*/.minio.sys/*' -exec stat -c '%s' {} + | awk '{s+=$1} END {print s+0}')"
elif [ -d "$BACKUP_DIR/minio" ]; then
  REST_MINIO_CNT="$(find "$BACKUP_DIR/minio" -type f | wc -l)"
  REST_MINIO_BYTES="$(find "$BACKUP_DIR/minio" -type f -exec stat -c '%s' {} + | awk '{s+=$1} END {print s+0}')"
else
  REST_MINIO_CNT="-1"
  REST_MINIO_BYTES="-1"
fi

echo "  Live MinIO    : $LIVE_MINIO_CNT files, $LIVE_MINIO_BYTES bytes"
echo "  Restored MinIO: $REST_MINIO_CNT files, $REST_MINIO_BYTES bytes"
if [ "$LIVE_MINIO_CNT" = "$REST_MINIO_CNT" ] && [ "$LIVE_MINIO_BYTES" = "$REST_MINIO_BYTES" ]; then
  record_result "MINIO" "PASSED" "Exact match ($REST_MINIO_CNT files, $REST_MINIO_BYTES bytes)"
else
  record_result "MINIO" "FAILED" "Mismatch: live=($LIVE_MINIO_CNT files, $LIVE_MINIO_BYTES B) vs restored=($REST_MINIO_CNT files, $REST_MINIO_BYTES B)"
fi

# 4. ChromaDB integrity & embeddings row count check
echo ""
echo "[Check 5/5] Extracting ChromaDB backup, running SQLite integrity_check & comparing count..."
if [ ! -f "$BACKUP_DIR/chroma.tar.gz" ]; then
  record_result "CHROMA" "FAILED" "chroma.tar.gz missing"
else
  mkdir -p "$WORK_DIR/chroma"
  tar -xzf "$BACKUP_DIR/chroma.tar.gz" -C "$WORK_DIR/chroma"
  CHROMA_SQLITE="$WORK_DIR/chroma/chroma_data/chroma.sqlite3"
  if [ ! -f "$CHROMA_SQLITE" ]; then
    record_result "CHROMA" "FAILED" "chroma.sqlite3 missing in archive"
  else
    CHROMA_CHECK_OUT="$("$PY_BIN" -c '
import json, sqlite3, sys, urllib.request
db_path, api_url = sys.argv[1], sys.argv[2]
conn = sqlite3.connect(db_path)
integrity = conn.execute("PRAGMA integrity_check;").fetchone()[0]
emb_count = conn.execute("SELECT count(*) FROM embeddings;").fetchone()[0]
conn.close()
cols = json.loads(urllib.request.urlopen(api_url, timeout=5).read().decode())
live_count = 0
for col in cols:
    cid = col["id"]
    c_url = f"{api_url}/{cid}/count"
    live_count += int(urllib.request.urlopen(c_url, timeout=5).read().decode())
print(f"{integrity}|{emb_count}|{live_count}")
' "$CHROMA_SQLITE" "$CHROMA_API")"
    INTEGRITY="${CHROMA_CHECK_OUT%%|*}"
    REST="${CHROMA_CHECK_OUT#*|}"
    EMB_CNT="${REST%%|*}"
    LIVE_VEC_CNT="${REST#*|}"
    echo "  SQLite PRAGMA integrity_check: $INTEGRITY"
    echo "  Backup embeddings row count  : $EMB_CNT"
    echo "  Live ChromaDB vector count   : $LIVE_VEC_CNT"
    if [ "$INTEGRITY" = "ok" ] && [ "$EMB_CNT" = "$LIVE_VEC_CNT" ]; then
      record_result "CHROMA" "PASSED" "PRAGMA integrity_check=ok, embeddings=$EMB_CNT matches live=$LIVE_VEC_CNT"
    else
      record_result "CHROMA" "FAILED" "integrity=$INTEGRITY, backup=$EMB_CNT, live=$LIVE_VEC_CNT"
    fi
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
