# Enterprise RAG Knowledge Bot

<p align="center">
  <a href="https://www.youtube.com/watch?v=LDuIAeNBLmY"><img src="docs/demo.gif" alt="Enterprise Knowledge Bot demo: document ingestion, cited answers, source inspector and exact CSV answer" width="800"></a>
</p>
<p align="center"><b>▶ Full demo video: <a href="https://www.youtube.com/watch?v=LDuIAeNBLmY">youtu.be/LDuIAeNBLmY</a></b></p>

A multi-tenant RAG (Retrieval-Augmented Generation) and Knowledge Graph platform for secure enterprise document search, question answering, tabular data analytics, and multi-hop relationship reasoning.

Built with **Next.js 15**, **FastAPI**, **PostgreSQL 16**, **ChromaDB 0.5.20**, **Redis 7.4**, **Celery**, and **NetworkX**, and deployed as a hardened **Docker Compose** stack. It provides tenant isolation, organization-level document governance, hybrid dense + sparse + graph retrieval with cross-encoder re-ranking, and live ingestion progress.

---

## 🎯 Enterprise Use Case & Governance

In enterprise environments, corporate knowledge is spread across unstructured policies, tabular spreadsheets, and relationships between systems, teams, and incidents:
1. **Organization-Level Multi-Tenancy:** Tenant isolation across PostgreSQL, ChromaDB, document storage, BM25, and the Knowledge Graph.
2. **Dual-Tier Role Hierarchy:**
   - **Platform SuperAdmin:** Cross-tenant health and audit visibility (`/platform-admin`).
   - **Tenant SuperAdmin:** Single organization owner with member management and atomic ownership transfer.
   - **Tenant Admin & Editor:** Global organizational corpus governance (`is_global=1`).
   - **Tenant Member (`user`):** Sandboxed private document uploads and unified querying.
3. **Cited & Grounded Answers:** A context-only prompt, with answers citing source filenames, chunk IDs, page numbers, and **Graph Link** entity badges.
4. **Intelligent Tabular Data Routing:** CSV datasets are routed to an in-memory Pandas Data Analysis Agent for exact aggregations.
5. **Decoupled Asynchronous Processing:** File parsing, OCR, chunking, embedding, and entity-relation extraction run on Celery workers backed by Redis.

---

## 🚀 Key Features & Implemented Capabilities

### 🧠 Advanced Hybrid RAG & Knowledge Graph
- **Hybrid Retrieval Fusion:** Queries dense embeddings (ChromaDB) and sparse lexical matching (BM25) and merges them with **Reciprocal Rank Fusion (RRF, k = 60)**.
- **Knowledge Graph RAG Engine:** A hybrid rule-based and LLM entity-relation extractor indexes entities (`INCIDENT`, `SYSTEM`, `POLICY`, etc.) into an in-memory **NetworkX** `MultiDiGraph` persisted in PostgreSQL. BFS ego-subgraph traversal adds relationship context to the prompt.
- **Neural Cross-Encoder Re-Ranking:** Re-scores candidate chunks with `cross-encoder/ms-marco-MiniLM-L-6-v2`, run locally on **ONNX Runtime** (no PyTorch).
- **Maximal Marginal Relevance (MMR):** Word-overlap (Jaccard) diversity filtering with $\lambda = 0.1$, so only near-duplicates are penalized.
- **LLM Query Expansion:** Generates 3 alternative phrasings of the question to reduce vocabulary mismatch.
- **Executive Summaries:** Generates and indexes a document overview chunk during ingestion.
- **Multi-Provider LLM Factory:** **Groq** (default: `openai/gpt-oss-120b` with local ONNX `all-MiniLM-L6-v2` embeddings), **OpenAI** (`gpt-4o-mini`, `text-embedding-3-small`), and **Mistral** (`mistral-small-latest`, `mistral-embed`).

### 📦 Storage & Ingestion Transparency
- **Pluggable Document Storage:** `STORAGE_BACKEND=local` (the deployed setting) stores files on the host data folder under per-tenant paths. An S3/MinIO provider with presigned URLs also exists in `src/storage.py` but is not deployed.
- **Real-Time Ingestion Stepper:** The worker reports step-by-step progress (`Parsing` $\rightarrow$ `Chunking` $\rightarrow$ `Summarizing` $\rightarrow$ `Embedding` $\rightarrow$ `Indexed`), polled every second via `/tasks/{task_id}`.
- **Multi-Format Ingestion:** Parsers for `.pdf`, `.docx`, `.txt`, and `.csv` with Tesseract OCR fallback for scanned PDFs.

### 📊 Observability & Cost Governance
- **Tracing:** Custom `RAGTrace` spans across retrieval, graph expansion, and generation, sent to **Langfuse** when its keys are set.
- **Tenant Token Accounting:** Per-organization token usage (tiktoken estimate) stored on the `tenants` table.
- **Monthly Budget Caps:** 500,000 tokens per tenant by default; queries are rejected with `HTTP 402 Payment Required` once the cap is reached (platform admins are exempt).
- **CSV Exports:** Tenant activity export (`/admin/activity/export`) and cross-tenant platform export (`/platform/export/csv`).

### 💻 Web Experience (Next.js 15 & React 19)
- **Precision Dossier UI:** Calibrated OKLCH dark graphite design, 1px hairlines, Archival Brass citations, Emerald SQL chips, and Violet Graph badges.
- **Token Streaming:** Answers stream as a chunked `text/plain` response (not SSE), with sources sent after a marker, rendered live as Markdown with tables and Prism code highlighting.
- **Dual Mention Autocomplete:** Target specific global documents (`@filename`) or private documents (`!filename`).
- **Knowledge Graph Explorer:** Admin tab for inspecting nodes, relationship edges, and ego-subgraphs.

---

## 🏗️ System Architecture

```text
            Internet ──► AlphaLabs WireGuard edges ──► host nginx on hphome (TLS, /api/ → backend)
                                                              │
                          ┌───────────────────────────────────┴───────────────────────┐
                          ▼ 127.0.0.1:3000                                            ▼ 127.0.0.1:8000
             ┌─────────────────────────┐        REST + streamed text      ┌─────────────────────────┐
             │   frontend (Next.js 15) │ ────────────────────────────────►│   backend (FastAPI)     │
             └─────────────────────────┘                                  └───┬─────────┬──────┬────┘
   Docker network "web" ─────────────────────────────────────────────────────┼─────────┼──────┼─────
   Docker network "data" (internal, no internet, no host ports)              │         │      │
                     ┌──────────────────────┬────────────────────────────────┘         │      │
                     ▼                      ▼                                          ▼      │
        ┌─────────────────────┐  ┌─────────────────────┐              ┌──────────────────┐   │
        │  redis 7.4 (broker, │  │  chromadb 0.5.20    │              │  db: Postgres 16 │◄──┘
        │  cache, revocation) │  │  (vectors)          │              │  (chatdb)        │
        └──────────┬──────────┘  └──────────▲──────────┘              └────────▲─────────┘
                   ▼                        │                                  │
        ┌───────────────────────────────────┴──────────────────────────────────┴───┐
        │  worker: Celery (OCR, chunking, embeddings, graph extraction)             │
        └───────────────────────────────────────────────────────────────────────────┘
          Uploaded files + Chroma data: bind mounts under KB_DATA_ROOT (HDD)
          Postgres + Redis data: named Docker volumes (SSD)
```

---

## 🛠️ Tech Stack & Service Matrix

Everything runs as one Docker Compose project named `knowledge-bot`. Every container runs as a non-root user with a read-only root filesystem, all capabilities dropped, `no-new-privileges`, and CPU, memory and process limits.

| Compose service | Image / Runtime | Host port | Networks | Data |
|---|---|---|---|---|
| **frontend** | Node.js 22 (Next.js standalone), `knowledge-bot-frontend:local` | `127.0.0.1:3000` | web | none |
| **backend** | Python 3.12 (Uvicorn / FastAPI), `knowledge-bot-backend:local` | `127.0.0.1:8000` | data, web | `KB_DATA_ROOT/data` |
| **worker** | Celery 5.4, same image as backend, `--concurrency=2` | none | data, web | `KB_DATA_ROOT/data` |
| **redis** | `redis:7.4-alpine` (password, AOF on) | none | data | volume `redisdata` |
| **chromadb** | `chromadb/chroma:0.5.20` | none | data | `KB_DATA_ROOT/chroma` |
| **db** | `postgres:16-alpine` (`chatdb`) | none | data | volume `pgdata` |

The public site `https://knowledge.alphalabs.nurexia.co` is served by the host's nginx, which proxies `/` to `127.0.0.1:3000` and `/api/` to `127.0.0.1:8000`. A reference site config is in [`deploy/nginx/`](deploy/nginx/), including an optional password gate ([`LOGIN-GATE.md`](deploy/nginx/LOGIN-GATE.md)).

---

## 📁 Repository Structure

```text
.
├── docker-compose.yml              # 6-service stack (frontend, backend, worker, redis, chromadb, db)
├── .env.example                    # Template for .env (secrets + settings; .env is never committed)
├── deploy/nginx/                   # Host nginx site config + optional login gate guide
├── docker/chroma/log_config.yml    # ChromaDB logging config (mounted read-only)
├── docs/
│   ├── ARCHITECTURE.md             # Architecture, data flow, schemas
│   ├── ROADMAP.md                  # Milestones and history
│   └── multi_tenancy_implementation_plan.md # Multi-tenant isolation design
├── frontend/                       # Next.js 15 web application
│   ├── app/                        # admin/, auth/callback/, login/, platform-admin/, register/, page.tsx (chat)
│   ├── components/ hooks/ lib/     # UI components, task polling hook, API URL resolver
│   └── Dockerfile                  # Next.js standalone container build
├── knowledge-bot/                  # FastAPI backend and RAG engine
│   ├── api/                        # main.py (chat, query, upload, tasks), auth.py, admin.py, graph.py,
│   │                               # platform.py, sso.py, dependencies.py, limiter.py
│   ├── src/                        # generation/, graph/, ingestion/, retrieval/, sso/, storage.py,
│   │                               # telemetry.py, models.py, worker.py, config.py, ...
│   ├── scripts/                    # healthcheck.py, verify_multi_tenancy.py, test_live_ingest_query.py,
│   │                               # migrate_uploads_to_minio.py (only for the optional S3 backend)
│   ├── tests/                      # Unit, API, SSO and Knowledge Graph tests (not in the image)
│   ├── Dockerfile                  # Backend + worker image (ONNX Runtime, Tesseract)
│   ├── requirements.txt            # Runtime dependencies
│   └── requirements-dev.txt        # Test and evaluation tools
├── scripts/
│   ├── backup/                     # kb_backup.sh, kb_restore_drill.sh, systemd/ (nightly timer)
│   └── maintenance/                # kb_monthly_rebuild.sh, systemd/ (monthly rebuild + audit timer)
└── test_data/                      # Sample files (TXT, CSV) for manual testing
```

---

## 📦 Setup & Deployment (Docker Compose)

### 1. Configure
```bash
cp .env.example .env
chmod 600 .env
# Fill in the [GENERATED] values with fresh random strings (e.g. `openssl rand -hex 32`)
# and the [YOU] values (at least GROQ_API_KEY). Set KB_DATA_ROOT to the host data folder.
```

Sign-up is by invitation: a new account needs an organization's join code (shown to admins on the Admin page). Set `ALLOW_OPEN_REGISTRATION=true` in `.env` only if anyone should be able to sign up and create organizations.

### 2. Build and start
```bash
docker compose up -d --build
docker compose ps          # all six services should become "healthy"
```

### 3. Day-to-day
```bash
docker compose logs -f backend worker        # live logs
docker compose restart backend worker        # restart the app containers
docker compose up -d --build backend worker  # rebuild after a backend code change
docker compose up -d --build frontend        # rebuild after a frontend code change
```

### 4. Tests and diagnostics

The unit tests are not baked into the production image. Run them in a throwaway container from the backend image (no network, read-only), with pytest installed into a temporary folder:

```bash
D=$(mktemp -d)
docker run --rm -u 1000:1000 -e HOME=/tmp -v "$D:/deps" python:3.12-slim \
  pip install -q --target /deps pytest==9.1.1 pytest-mock==3.17.0
docker run --rm --network none --read-only --tmpfs /tmp \
  --tmpfs /app/data:uid=1000 --tmpfs /app/logs:uid=1000 \
  --cap-drop ALL --security-opt no-new-privileges \
  -e PYTHONPATH=/deps -e PYTHONDONTWRITEBYTECODE=1 -e JWT_SECRET_KEY=test-only \
  -v "$D:/deps:ro" -v "$PWD/knowledge-bot/tests:/app/tests:ro" \
  knowledge-bot-backend:local \
  python -m pytest tests -q -p no:cacheprovider --ignore=tests/test_rag_evaluation.py
rm -rf "$D"
```

Last run: **94 passed**. `tests/test_rag_evaluation.py` is left out: it needs a live LLM key and `requirements-dev.txt`.

Two more scripts exist for development stacks. **Don't run them against production data** without a backup:
- `scripts/verify_multi_tenancy.py`: a multi-tenancy diagnostic that creates and changes test tenants, users and transfers in the database it connects to.
- `scripts/test_live_ingest_query.py`: an end-to-end check that uploads a test document as `admin`, waits for indexing, then asks a question (uses LLM tokens). Run it with `docker compose exec backend python scripts/test_live_ingest_query.py`.

### 5. Backups & Restore

`knowledge-bot-backup.timer` (user timer, 03:00 India time = 21:30 UTC, `Persistent=true`) runs [`scripts/backup/kb_backup.sh`](scripts/backup/kb_backup.sh) nightly into `/mnt/SG1T/backups/knowledge-bot/<YYYY-MM-DD_HHMMSS>/` (mode `0700`, 7-day retention):

- **Coverage:** PostgreSQL `chatdb.dump` (`pg_dump -Fc` via `docker compose exec`, checked with `pg_restore --list`), Redis `redis.rdb`, ChromaDB `chroma.tar.gz` (container paused for a few seconds), app data `data.tar.gz` (uploaded documents), `config/` (`.env` + `docker-compose.yml`), and `MANIFEST.txt` (SHA-256 checksums, last line `SUCCESS`).
- **Safety:** Never restore into the live `chatdb` without an explicit decision and downtime. The restore drill only uses a scratch database (`kb_restore_drill`) and drops it afterwards.

```bash
# On-demand backup and its log
systemctl --user start knowledge-bot-backup.service
journalctl --user -u knowledge-bot-backup.service -n 50 --no-pager

# Non-destructive restore drill against the latest backup
./scripts/backup/kb_restore_drill.sh "$(ls -1dt /mnt/SG1T/backups/knowledge-bot/20*/ | head -n1)"

# Timer schedule
systemctl --user list-timers "knowledge-bot-*"
```

### 6. Portfolio demo (optional)

The `demo` service ([`knowledge-bot/api/demo.py`](knowledge-bot/api/demo.py)) answers questions about three fictional documents for the public portfolio. It has no accounts, uploads, stored history or host port, and no connection to the app's databases or files. Only containers on the `kb-demo` network can reach it, at `http://knowledge-demo:8000`.

- **Key:** put a separate Groq key in `.env.demo` (`GROQ_API_KEY=...`, `chmod 600`, git-ignored). Without it, the demo starts but answers with 503.
- **Limits:** 2 AI calls a minute and 35 a day for the whole site, 300 characters per question. Repeated questions come from a temporary cache. The portfolio must add its own limit per visitor.
- **Endpoints:** `GET /health`, `GET /demo/info`, and `POST /demo/ask` with `{"question": "..."}` or `{"preset": "incident"}`.

```bash
docker compose up -d demo
```

### 7. Monthly rebuild & audit

`knowledge-bot-rebuild.timer` (user timer, first Sunday of each month, 14:00 India time) runs [`scripts/maintenance/kb_monthly_rebuild.sh`](scripts/maintenance/kb_monthly_rebuild.sh): it rebuilds the images on fresh base layers, audits dependencies, and rolls back automatically if the new containers do not become healthy.

### Access Points
- **Web application:** [https://knowledge.alphalabs.nurexia.co](https://knowledge.alphalabs.nurexia.co) *(on the server: http://127.0.0.1:3000)*
- **Readiness probe:** [https://knowledge.alphalabs.nurexia.co/api/ready](https://knowledge.alphalabs.nurexia.co/api/ready) *(on the server: http://127.0.0.1:8000/ready)*
- Postgres, Redis and ChromaDB have no host ports. Reach them with `docker compose exec <service> ...`.

---

## 🗺️ Roadmap & Current Status

| Milestone | Status | Description |
|---|:---:|---|
| **Phase 1: Ingestion Engine** | ✅ **Completed** | PDF+OCR, DOCX, TXT, CSV parsing |
| **Phase 2: Hybrid Vector Store** | ✅ **Completed** | ChromaDB, BM25, and metadata indexing |
| **Phase 3: Tabular Agent** | ✅ **Completed** | In-memory Pandas agent for CSV math |
| **Phase 4: Citations & Streaming** | ✅ **Completed** | LangChain prompt chains, executive summaries |
| **Phase 5: Relational DB & Auth** | ✅ **Completed** | PostgreSQL, JWT authentication, sessions |
| **Phase 6: Next.js 15 Frontend** | ✅ **Completed** | React 19, streamed Markdown answers, mentions |
| **Phase 7: Advanced Retrieval** | ✅ **Completed** | Standalone ChromaDB, Celery + Redis, RRF, CrossEncoder, MMR |
| **Phase 8: Ingestion Transparency** | ✅ **Completed** | Real-time upload status & task polling stepper |
| **Phase 9: Pluggable Storage** | ✅ **Completed** | Storage provider interface; S3/MinIO backend available, local storage deployed |
| **Phase 10: Graph RAG Engine** | ✅ **Completed** | Multi-tenant NetworkX/PostgreSQL Graph Store & Subgraph Fusion |
| **Phase 11: Observability & Cost** | ✅ **Completed** | Tracing spans (Langfuse), tenant token accounting & budget caps |
| **Phase 12: Enterprise SSO & SAML** | ✅ **Completed** | SAML 2.0 SP engine, OIDC, social login, Redis revocation |
| **Phase 13: Backup & Disaster Recovery** | ✅ **Completed** | Nightly backups & non-destructive restore drill |
| **Phase 14: Hardened Docker Deployment** | ✅ **Completed** | Docker Compose stack, ONNX models, monthly rebuild & audit |

See [docs/ROADMAP.md](docs/ROADMAP.md) for details.

---

## 👨‍💻 Author & Contributions

Built by Mohammed Hassan — B.E. AIML, MJCET Hyderabad  
- **GitHub:** [@Hassan092-prog](https://github.com/Hassan092-prog)  
- **Project Repository:** [enterprise-knowledge-bot](https://github.com/Hassan092-prog/enterprise-knowledge-bot)
