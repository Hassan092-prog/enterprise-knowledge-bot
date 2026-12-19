# Knowledge Bot Backend API & RAG Engine

The RAG (Retrieval-Augmented Generation) and Knowledge Graph engine for the Enterprise Knowledge Bot, built with FastAPI, PostgreSQL, ChromaDB, Celery, Redis, and NetworkX. In production it runs as the `backend` and `worker` services of the Docker Compose stack in the repository root (same image, `knowledge-bot-backend:local`).

---

## 🌟 Capabilities & Features

- **Decoupled Services:** Talks to a standalone **ChromaDB HTTP server** (`CHROMA_HOST`, `CHROMA_PORT`), **Redis 7.4**, and **PostgreSQL 16**.
- **Organization Multi-Tenancy:** Tenant isolation across vector, database, document storage, BM25, and knowledge graph queries.
- **Role-Based Access Control (RBAC):** Platform SuperAdmin (`is_platform_admin=True`), Tenant SuperAdmin, Tenant Admins, Editors, and Members.
- **Multi-Tenant Knowledge Graph:** Rule-based + LLM entity-relationship extractor, NetworkX in-memory ego-subgraph search, PostgreSQL persistence, and graph context injection.
- **Asynchronous Ingestion Stepper:** The Celery worker reports ingestion stages (`Parsing` $\rightarrow$ `Chunking` $\rightarrow$ `Summarizing` $\rightarrow$ `Embedding` $\rightarrow$ `Graph Extraction` $\rightarrow$ `Ready`) via `/tasks/{task_id}`.
- **Pluggable Storage:** `StorageProvider` interface (`LocalStorageProvider`, `S3StorageProvider`) in `src/storage.py`. The deployed stack uses `STORAGE_BACKEND=local`.
- **Hybrid Search:** Dense ChromaDB embeddings plus sparse BM25 keyword matching, merged with **Reciprocal Rank Fusion (RRF)**.
- **Query Expansion & Routing:** LLM-generated query variations and routing of CSV questions to a Pandas agent.
- **Cross-Encoder & MMR:** `ms-marco-MiniLM-L-6-v2` re-scoring on ONNX Runtime, then word-overlap MMR diversity filtering ($\lambda = 0.1$).
- **Cost Governance:** Per-tenant monthly token budgets (default 500,000) with `HTTP 402` enforcement; tracing spans sent to Langfuse when configured.
- **Multi-Provider LLM Factory:** Groq (default, `openai/gpt-oss-120b`), OpenAI (`gpt-4o-mini`), and Mistral (`mistral-small-latest`).

---

## 🛠️ Technology Stack

| Layer | Technology |
|---|---|
| **API Framework** | FastAPI + Uvicorn (Python 3.12) |
| **Relational Database** | PostgreSQL 16 (SQLAlchemy ORM) |
| **Vector Store** | ChromaDB (standalone HTTP server, v0.5.20) |
| **Document Storage** | Local files (deployed); S3 / MinIO provider available |
| **Knowledge Graph** | NetworkX (in-memory MultiDiGraph) + PostgreSQL persistence |
| **Task Queue & Broker** | Celery 5.4 + Redis 7.4 |
| **RAG & Orchestration** | LangChain, rank-bm25, ONNX Runtime (MiniLM embeddings + cross-encoder) |
| **Document Parsers** | PyPDF, python-docx, Tesseract OCR (`pytesseract`, `pdf2image`) |
| **Observability** | Custom tracing spans (`src/telemetry.py`), optional Langfuse |

---

## 📁 Codebase Layout

```text
knowledge-bot/
├── api/
│   ├── main.py             # App setup, chat sessions, /query (streamed), /upload, documents, /tasks/{id}, health
│   ├── auth.py             # Registration, JWT login, join codes, role requests, OAuth login, tenant domains
│   ├── admin.py            # Admin statistics, user roles, access requests, global docs, activity export
│   ├── platform.py         # Cross-tenant platform superadmin endpoints (budgets, CSV export)
│   ├── graph.py            # Knowledge Graph endpoints (/graph/stats, /subgraph, /entity, /rebuild, ...)
│   ├── sso.py              # Enterprise SSO (/auth/sso/...: SAML, OIDC, discovery, revocation)
│   ├── dependencies.py     # DB session, current user, tenant isolation & RBAC dependencies
│   └── limiter.py          # Redis-backed rate limits
│   ├── demo.py             # Separate public portfolio demo app (own container, fictional documents)
├── src/
│   ├── generation/llm_chain.py  # Prompts, condensing, streaming, graph context fusion
│   ├── graph/              # base.py, extractor.py, fusion.py, networkx_store.py
│   ├── ingestion/          # chunker.py, document_loader.py (PDF + OCR, DOCX, TXT, CSV)
│   ├── retrieval/          # retriever.py, router.py, summarizer.py, tabular_agent.py,
│   │                       # vector_store.py, onnx_models.py
│   ├── sso/                # base.py, saml.py, oidc.py, revocation.py, validators.py
│   ├── activity.py         # Tenant audit log helpers
│   ├── auth.py             # Password hashing, JWT creation
│   ├── cache.py            # Redis client and cache helpers
│   ├── config.py           # Settings and startup validation
│   ├── database.py         # SQLAlchemy engine, sessions, startup schema updates, budget helpers
│   ├── llm_factory.py      # LLM provider factory (Groq, OpenAI, Mistral)
│   ├── logger.py           # Logging setup
│   ├── models.py           # SQLAlchemy models
│   ├── oauth.py            # Google / GitHub / Microsoft login
│   ├── storage.py          # Local and S3 storage providers
│   ├── telemetry.py        # Token counting, tracing spans, Langfuse client
│   └── worker.py           # Celery app and ingestion tasks
├── scripts/
│   ├── healthcheck.py      # Docker health check probe
│   ├── verify_multi_tenancy.py # Multi-tenancy diagnostic (writes test records; dev stacks only)
│   ├── test_live_ingest_query.py # End-to-end upload → index → query check
│   └── migrate_uploads_to_minio.py # Copy local uploads to S3 / MinIO (optional S3 backend)
├── tests/                  # test_api, test_chunker, test_document_loader, test_graph, test_sso,
│                           # test_rag_evaluation (not copied into the image)
├── Dockerfile              # Backend + worker image
├── requirements.txt        # Runtime dependencies
└── requirements-dev.txt    # pytest, ragas and other dev tools
```

---

## ⚙️ Configuration

All settings come from the repository-root `.env` (copy `.env.example`, `chmod 600`). `docker-compose.yml` passes them to the `backend` and `worker` containers and builds the connection URLs itself:

- `DATABASE_URL` → `postgresql://…@db:5432/chatdb`, `REDIS_URL` → `redis://:…@redis:6379/0`, `CHROMA_HOST=chromadb`, `CHROMA_PORT=8000`, `STORAGE_BACKEND=local`.
- You set: `POSTGRES_PASSWORD`, `REDIS_PASSWORD`, `JWT_SECRET_KEY`, `LLM_PROVIDER` (default `groq`) and its API key, `CORS_ORIGINS`, SSO / OAuth settings, `GRAPH_ENABLED`, `GRAPH_EXTRACTION_MODE`, `KB_DATA_ROOT`.

Other defaults live in `src/config.py` (for example `MAX_FILE_SIZE_MB=50`, `MAX_QUERY_LENGTH=2000`, `CHUNK_SIZE=1000`, `CHUNK_OVERLAP=200`, `RETRIEVAL_TOP_K=8`, `GRAPH_MAX_HOPS=2`).

---

## 🧪 Testing

The tests use an in-memory SQLite database and mocks, so they need no running services. They are not in the production image; the root [README](../README.md#4-tests-and-diagnostics) shows how to run them in a throwaway container from the backend image (last run: 94 passed).

`tests/test_rag_evaluation.py` needs a live LLM key and the packages in `requirements-dev.txt`.
