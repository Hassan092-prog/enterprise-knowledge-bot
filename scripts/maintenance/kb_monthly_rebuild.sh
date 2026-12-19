#!/usr/bin/env bash
# kb_monthly_rebuild.sh: monthly rebuild + audit for the Enterprise Knowledge Bot.
#
# 1. Builds fresh backend and frontend images (latest base-image patches) as :candidate.
# 2. Checks the candidates offline (every app import resolves, local models load).
# 3. Audits them (pip-audit on the backend packages, npm audit on the frontend lock).
#    Findings are REPORTED, not a reason to keep the old images: an advisory in a
#    pinned package is in the running image too, and needs a requirements change.
# 4. Switches backend, worker and frontend to the candidates, keeping the old images
#    as :previous, then runs smoke tests against the live stack.
# 5. If anything fails after the switch, rolls back to :previous automatically.
#
# Usage:  kb_monthly_rebuild.sh            full run (what the timer does)
#         kb_monthly_rebuild.sh --check-only   steps 1-3 only, never touches the live stack
# Result: last line in ~/.local/state/knowledge-bot/rebuild-status.txt,
#         one line per run in rebuild-history.log there, full log in the journal.
set -Eeuo pipefail

PROJECT=/home/hassan/Documents/Hassan/coding_projects/enterprise-knowledge-bot
STATE=${KB_REBUILD_STATE:-$HOME/.local/state/knowledge-bot}
MIN_FREE_GB=8
BUILD_WAIT_MAX=7200          # wait up to 2 h for other projects' builds to finish
CHECK_ONLY=0; [[ "${1:-}" == "--check-only" ]] && CHECK_ONLY=1

mkdir -p "$STATE"; cd "$PROJECT"
STARTED=$(date -u +%Y-%m-%dT%H:%MZ)
SWITCHED=0; AUDIT="not run"
log(){ echo "[$(date -u +%H:%M:%S)] $*"; }
finish(){ # $1 = OK|FAILED|SKIPPED|ROLLED-BACK, $2 = detail
  local line="$STARTED $1 (mode=$([[ $CHECK_ONLY == 1 ]] && echo check-only || echo full)) audit: $AUDIT; $2"
  echo "$line" > "$STATE/rebuild-status.txt"; echo "$line" >> "$STATE/rebuild-history.log"
  log "RESULT: $line"
}
on_error(){
  local rc=$? where="line $1"
  trap - ERR
  if [[ $SWITCHED == 1 ]]; then rollback "$where"; exit 1; fi
  docker image rm knowledge-bot-backend:candidate knowledge-bot-frontend:candidate >/dev/null 2>&1 || true
  finish FAILED "stopped at $where (exit $rc); live stack not touched"; exit 1
}
trap 'on_error $LINENO' ERR

exec 9>"$STATE/rebuild.lock"
flock -n 9 || { log "another rebuild is running"; exit 0; }

wait_healthy(){ # services... ; up to 5 min
  for _ in $(seq 1 60); do
    local s; s=$(docker compose ps --format '{{.Service}}={{.Health}}' "$@" | tr '\n' ' ')
    [[ "$s" != *starting* && "$s" != *unhealthy* && $(wc -w <<<"$s") -eq $# ]] && { log "healthy: $s"; return 0; }
    sleep 5
  done
  log "not healthy in time: $s"; return 1
}

rollback(){
  log "ROLLING BACK to :previous ($1)"
  docker tag knowledge-bot-backend:previous  knowledge-bot-backend:local
  docker tag knowledge-bot-frontend:previous knowledge-bot-frontend:local
  docker compose up -d --no-build --no-deps backend worker frontend
  if wait_healthy backend worker frontend; then
    finish ROLLED-BACK "smoke test failed at $1; previous images restored and healthy"
  else
    finish FAILED "smoke test failed at $1 AND rollback is not healthy: check docker compose ps"
  fi
}

# ---- 1. preflight ----------------------------------------------------------------
free_gb=$(df -BG --output=avail / | tail -1 | tr -dc 0-9)
(( free_gb >= MIN_FREE_GB )) || { finish SKIPPED "only ${free_gb} GB free on /"; exit 0; }
if [[ $CHECK_ONLY == 0 ]]; then wait_healthy db redis chromadb backend worker frontend; fi
waited=0
while pgrep -f '^docker (compose |buildx )?build' >/dev/null; do
  (( waited >= BUILD_WAIT_MAX )) && { finish SKIPPED "another project's build ran for over 2 h"; exit 0; }
  log "another image build is running; waiting"; sleep 60; waited=$((waited + 60))
done

# ---- 2. build candidates (fresh base images, no cache) ---------------------------
log "building backend candidate"
docker build --pull --no-cache -q -t knowledge-bot-backend:candidate ./knowledge-bot
log "building frontend candidate"
docker build --pull --no-cache -q --build-arg 'BACKEND_INTERNAL_URL=http://backend:8000/:path*' \
  -t knowledge-bot-frontend:candidate ./frontend

# ---- 3. offline checks on the candidates -----------------------------------------
log "offline checks"
docker run --rm --network none --read-only --tmpfs /tmp --tmpfs /app/data:uid=1000 --tmpfs /app/logs:uid=1000 \
  --entrypoint python knowledge-bot-backend:candidate -c "
import logging; logging.disable(logging.CRITICAL)
import api.main, src.worker
from src.retrieval.onnx_models import OnnxSentenceEmbedder, OnnxCrossEncoder
import numpy as np
e = OnnxSentenceEmbedder('all-MiniLM-L6-v2').encode(['quarterly revenue', 'revenue for the quarter'])
s = OnnxCrossEncoder('cross-encoder/ms-marco-MiniLM-L-6-v2').predict([('What was revenue?', 'Revenue was 48 million.'), ('What was revenue?', 'Wear gloves.')])
assert e.shape == (2, 384) and float(e[0] @ e[1]) > 0.7 and s[0] > s[1], (e.shape, float(e[0] @ e[1]), s)
print('candidate backend OK')" 2>&1 | grep -v telemetry
docker run --rm --network none --read-only --tmpfs /tmp --entrypoint node knowledge-bot-frontend:candidate \
  -e "require('fs').accessSync('server.js'); console.log('candidate frontend OK')"

# ---- 4. audits (reported, not blocking) ------------------------------------------
log "auditing"
tmp=$(mktemp -d); chmod 755 "$tmp"
docker run --rm --entrypoint python knowledge-bot-backend:candidate -c \
  "import importlib.metadata as m; print('\n'.join(sorted({f\"{d.metadata['Name']}=={d.version}\" for d in m.distributions()})))" > "$tmp/freeze.txt"
chmod 644 "$tmp/freeze.txt"
pip_out=$(docker run --rm --cap-drop ALL --security-opt no-new-privileges -u 1000:1000 -e HOME=/tmp -v "$tmp:/w:ro" python:3.12-slim sh -c \
  'pip install -q --user pip-audit 2>/dev/null; /tmp/.local/bin/pip-audit -r /w/freeze.txt --no-deps --disable-pip --progress-spinner off 2>/dev/null' || true)
pip_n=$(grep -cE '^[A-Za-z0-9_.-]+ +[0-9][^ ]* +[A-Z]+-' <<<"$pip_out" || true)
npm_out=$(docker run --rm --cap-drop ALL --security-opt no-new-privileges -u 1000:1000 -e HOME=/tmp -e npm_config_cache=/tmp/npm \
  -e npm_config_update_notifier=false -v "$PWD/frontend/package.json:/w/package.json:ro" -v "$PWD/frontend/package-lock.json:/w/package-lock.json:ro" \
  -w /w node:22-slim npm audit --package-lock-only 2>&1 | tail -3 || true)
rm -rf "$tmp"
AUDIT="pip ${pip_n} advisories, npm: $(grep -oE 'found [0-9]+ vulnerabilit[a-z]+|[0-9]+ vulnerabilit[a-z]+ \([^)]*\)' <<<"$npm_out" | head -1)"
log "audit: $AUDIT"
[[ $pip_n -gt 0 ]] && { log "pip-audit findings:"; grep -E '^[A-Za-z0-9_.-]+ +[0-9]' <<<"$pip_out" | sed 's/^/    /'; }

if [[ $CHECK_ONLY == 1 ]]; then
  docker image rm knowledge-bot-backend:candidate knowledge-bot-frontend:candidate >/dev/null
  finish OK "candidates built and checked; live stack not touched"; exit 0
fi

# ---- 5. switch -------------------------------------------------------------------
log "switching to the new images (old ones kept as :previous)"
docker tag knowledge-bot-backend:local   knowledge-bot-backend:previous
docker tag knowledge-bot-frontend:local  knowledge-bot-frontend:previous
docker tag knowledge-bot-backend:candidate  knowledge-bot-backend:local
docker tag knowledge-bot-frontend:candidate knowledge-bot-frontend:local
SWITCHED=1
docker compose up -d --no-build --no-deps backend worker frontend
wait_healthy backend worker frontend

# ---- 6. smoke tests against the live stack ---------------------------------------
log "smoke tests"
code(){ curl -s -o /dev/null -w '%{http_code}' "$@"; }
[[ $(code http://127.0.0.1:8000/health) == 200 ]]
[[ $(code http://127.0.0.1:8000/ready)  == 200 ]]
[[ $(code http://127.0.0.1:3000/)       == 200 ]]
[[ $(code http://127.0.0.1:3000/api/health) == 200 ]]
TOKEN=$(docker compose exec -T backend python - 2>/dev/null <<'PY' | sed -n 's/^TOKEN=//p' | tail -1
import logging; logging.disable(logging.CRITICAL)
from src.database import SessionLocal
from src.models import User
from src.auth import create_user_token
db = SessionLocal(); u = db.query(User).filter(User.id == 4).first()
print("TOKEN=" + create_user_token(u))
PY
)
[[ "$TOKEN" =~ ^[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+$ ]]
auth=(-H "Authorization: Bearer $TOKEN")
[[ $(code "${auth[@]}" http://127.0.0.1:8000/auth/me) == 200 ]]
docs=$(curl -s "${auth[@]}" http://127.0.0.1:8000/documents)
grep -q 'Acme_Corporation_Q3_Financial_Review.txt' <<<"$docs"
cmp -s <(curl -s "${auth[@]}" http://127.0.0.1:8000/documents/Acme_Corporation_Q3_Financial_Review.txt/download) \
       /mnt/SG1T/docker-data/knowledge-bot/data/uploads/tenants/2/global/Acme_Corporation_Q3_Financial_Review.txt
[[ $(code -X POST "${auth[@]}" http://127.0.0.1:8000/auth/logout) == 200 ]]
[[ $(code "${auth[@]}" http://127.0.0.1:8000/auth/me) == 401 ]]
unset TOKEN auth
# Stored vectors must still match what the new image computes (no re-index needed).
docker compose exec -T backend python - <<'PY' 2>&1 | grep -v telemetry
import logging, os; logging.disable(logging.CRITICAL)
import numpy as np, chromadb
from chromadb.config import Settings
from src.retrieval.onnx_models import OnnxSentenceEmbedder
cl = chromadb.HttpClient(host=os.environ["CHROMA_HOST"], port=int(os.environ.get("CHROMA_PORT", "8000")), settings=Settings(anonymized_telemetry=False))
c = cl.list_collections()[0]; col = cl.get_collection(getattr(c, "name", c))
got = col.get(limit=10, include=["embeddings", "documents"])
old = np.array(got["embeddings"], dtype=np.float32)
new = OnnxSentenceEmbedder("all-MiniLM-L6-v2").encode(got["documents"])
cos = (old * new).sum(1) / (np.linalg.norm(old, axis=1) * np.linalg.norm(new, axis=1))
assert cos.min() >= 0.999, cos.min()
print(f"embedding parity OK (min cosine {cos.min():.6f})")
PY
SWITCHED=0

# The portfolio demo uses the backend image. A problem there never rolls back the app.
if [[ -n $(docker compose ps -q demo) ]]; then
  if docker compose up -d --no-build --no-deps demo && wait_healthy demo; then log "demo container updated"
  else log "WARNING: demo container is not healthy; the main app is fine"; fi
fi

# ---- 7. done ---------------------------------------------------------------------
docker image rm knowledge-bot-backend:candidate knowledge-bot-frontend:candidate >/dev/null 2>&1 || true
finish OK "new images live; previous kept as :previous; backend $(docker image inspect -f '{{.Size}}' knowledge-bot-backend:local | awk '{printf "%.2f GB", $1/1e9}')"
