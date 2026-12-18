# System Architecture & Technical Specification

This document provides an exhaustive architectural reference for the **Enterprise Knowledge Bot**, detailing container topology, data flows, database schemas, multi-tenant isolation, document storage, hybrid graph retrieval, and observability.

---

## 1. System Topology Overview

The system runs as a single **Docker Compose** project (`knowledge-bot`) on one Ubuntu 24.04 server. Only the frontend (`127.0.0.1:3000`) and backend (`127.0.0.1:8000`) are published, and only on loopback. Public HTTPS traffic for `https://knowledge.alphalabs.nurexia.co` arrives through the AlphaLabs WireGuard edge servers at the host's nginx, which proxies `/` to the frontend and `/api/` to the backend. Postgres, Redis and ChromaDB sit on an internal Docker network with no internet access and no host ports.

Every container runs as a non-root user with a read-only root filesystem, `cap_drop: ALL`, `no-new-privileges`, CPU / memory / pids limits, and a health check.

```mermaid
graph TB
    subgraph ClientLayer ["Client Layer"]
        UserBrowser["Web Browser (Member / Admin / SuperAdmin / PlatformAdmin)"]
    end

    subgraph Host ["Host (hphome)"]
        Nginx["Host nginx<br/>knowledge.alphalabs.nurexia.co<br/>/ → 127.0.0.1:3000, /api/ → 127.0.0.1:8000 (no buffering)"]
    end

    subgraph WebNet ["Docker network: web (172.30.42.0/24)"]
        NextJS["frontend: Next.js 15 standalone (Node 22, React 19)<br/>127.0.0.1:3000"]
        subgraph BackendAPI ["backend: FastAPI / Uvicorn (Python 3.12), 127.0.0.1:8000"]
            AuthModule["Auth & Multi-Tenant RBAC<br/>(JWT, bcrypt, SAML 2.0 SP, OIDC, social login)"]
            RouterEngine["Query Router (@global, !private, CSV)"]
            RetrieverFacade["Hybrid Retriever & RRF Fusion"]
            GraphEngine["Knowledge Graph Subgraph Engine"]
            TelemetryMeter["Tracing (Langfuse) & Token Budget"]
        end
        CeleryWorker["worker: Celery<br/>(OCR, Chunking, Embeddings, Graph Extraction)"]
    end

    subgraph DataNet ["Docker network: data (internal, no internet)"]
        RedisQueue["redis 7.4<br/>Broker, cache, token revocation"]
        PostgresDB[("db: PostgreSQL 16 (chatdb)<br/>Tenants, Users, Sessions, Graph, SSO")]
        ChromaServer[("chromadb 0.5.20<br/>Vectors (knowledge_base collection)")]
    end

    Files[("Host data folder (KB_DATA_ROOT)<br/>uploaded documents")]

    subgraph ExternalLLMs ["External Model Providers"]
        GroqAPI["Groq (default: openai/gpt-oss-120b)"]
        OpenAIAPI["OpenAI (gpt-4o-mini)"]
        MistralAPI["Mistral (mistral-small)"]
    end

    UserBrowser -->|HTTPS via WireGuard edges| Nginx
    Nginx --> NextJS
    Nginx -->|/api/| BackendAPI
    NextJS -->|/api rewrite or browser calls| BackendAPI
    BackendAPI -->|Enqueue ingestion tasks| RedisQueue
    RedisQueue -->|Dispatch task| CeleryWorker
    CeleryWorker -->|Read document| Files
    CeleryWorker -->|Store vectors & metadata| ChromaServer
    CeleryWorker -->|Persist nodes & edges| PostgresDB
    BackendAPI -->|Write uploads, serve downloads| Files
    BackendAPI -->|Tenants, users, sessions, graph, SSO| PostgresDB
    RetrieverFacade -->|Dense search, tenant_id filtered| ChromaServer
    RetrieverFacade -->|Traverse ego-subgraph| GraphEngine
    BackendAPI -->|Streaming LLM prompts| ExternalLLMs
    CeleryWorker -->|Summaries & graph extraction| ExternalLLMs
```

With the default `groq` provider, embeddings and cross-encoder re-ranking run locally on ONNX Runtime inside the backend and worker; document text still goes to the LLM provider for summaries, graph extraction and answers.

---

## 2. Ingestion Pipeline & Real-Time Stepper

Document uploads are stored by the API and processed asynchronously by Celery workers, so the API never blocks on parsing or embedding:

```mermaid
sequenceDiagram
    autonumber
    actor User as User / Admin
    participant UI as Next.js Frontend
    participant API as FastAPI Backend
    participant FS as Document Storage (local)
    participant Redis as Redis 7 Broker
    participant Worker as Celery Worker
    participant Chunker as Text Chunker & OCR
    participant LLM as LLM Embedder & Extractor
    participant Chroma as ChromaDB Server
    participant DB as PostgreSQL Database

    User->>UI: Select file (.pdf, .docx, .txt, .csv) & Click Upload
    UI->>API: POST /upload (or /admin/upload_global) + JWT Bearer
    API->>API: Validate file extension, MIME type & size (<= 50MB)
    API->>FS: Save file under uploads/tenant_{id}/ (global) or uploads/tenant_{id}/personal/{user_id}/
    API->>Redis: Enqueue process_document task, record task owner (task:owner:{id})
    API-->>UI: Return 200 OK {task_id, status: 'processing', filename}
    
    UI->>API: GET /tasks/{task_id} (Polling every 1s)
    
    Note over Worker,Redis: Asynchronous Celery Execution
    Redis->>Worker: Dispatch task: process_document
    Worker->>Worker: Update state: 'PROGRESS' (step: 'parsing')
    Worker->>FS: Read the stored file
    Worker->>Chunker: Parse text (trigger OCR if image-only PDF)
    Worker->>Worker: Update state: 'PROGRESS' (step: 'chunking')
    Worker->>Chunker: Split into recursive chunks (1000 chars, 200 overlap)
    Worker->>Worker: Update state: 'PROGRESS' (step: 'summarizing')
    Worker->>LLM: Generate executive summary chunk (for non-CSV)
    Worker->>Worker: Update state: 'PROGRESS' (step: 'embedding')
    Worker->>LLM: Compute dense vector embeddings (local ONNX MiniLM with Groq)
    Worker->>Chroma: Index chunks with namespaced IDs & tenant_id metadata
    Worker->>Worker: Update state: 'PROGRESS' (step: 'graph_extraction')
    Worker->>LLM: Extract entities & directed relations (global documents only)
    Worker->>DB: Bulk insert KnowledgeNodes and KnowledgeEdges
    Worker->>Redis: Bump bm25:version / graph:version so other processes reload caches
    Worker->>Worker: Update state: 'SUCCESS'
    Note over Worker,API: On failure, the worker sets state 'FAILED'; /tasks/{id} checks ownership via record_task_owner (fails closed with 403).
    
    UI->>API: GET /tasks/{task_id} -> {status: 'SUCCESS'}
    UI->>UI: Stepper completes -> Auto-refresh document list
```

---

## 3. Advanced Hybrid Retrieval & Generation Pipeline

The retrieval engine combines dense semantic search, sparse lexical BM25 matching, Knowledge Graph ego-subgraph traversal, Cross-Encoder re-ranking, and Maximal Marginal Relevance (MMR) diversity:

```mermaid
flowchart TD
    Start([User Query in Chat]) --> Auth[JWT & Tenant Validation]
    Auth --> BudgetCheck{Tenant Token Budget<br/>Check Monthly Cap}
    BudgetCheck -->|Budget Exceeded| PaymentRequired[HTTP 402 Payment Required]
    BudgetCheck -->|Budget OK| RouterCheck{Query Router:<br/>Target Type?}
    
    RouterCheck -->|CSV Target Detected| PandasAgent[Pandas Tabular Agent<br/>Executes DataFrame Python Analysis]
    PandasAgent --> StreamOutput([Stream text/plain response to frontend])
    
    RouterCheck -->|Textual Target| QueryExp[Query Expansion Engine<br/>LLM generates 3 synonymous search queries]
    
    QueryExp --> HybridFork[Concurrent Hybrid Retrieval]
    
    subgraph MultiModalRetrieval ["Multi-Modal Candidate Stage"]
        HybridFork --> Dense[Dense Vector Search<br/>ChromaDB HttpClient<br/>where: tenant_id == current_tenant]
        HybridFork --> Sparse[Sparse Lexical Search<br/>Tenant-Isolated BM25Okapi]
        HybridFork --> GraphTraversal[Knowledge Graph Traversal<br/>Entity Extraction -> 1-2 Hop BFS Ego-Subgraph<br/>NetworkX + PostgreSQL]
    end
    
    Dense --> RRF[Reciprocal Rank Fusion - RRF<br/>Score = SUM 1 / 60 + rank]
    Sparse --> RRF
    
    RRF --> Candidates[Top Candidate Chunks Pool<br/>up to 32]
    
    Candidates --> CrossEncoder[Cross-Encoder Neural Re-Ranker<br/>ms-marco-MiniLM-L-6-v2<br/>Calculates query-chunk cross-attention]
    
    CrossEncoder --> MMRFilter[MMR Diversity Filter<br/>Jaccard word overlap penalty<br/>Lambda = 0.1]
    
    MMRFilter --> AssembledText[Top 8 Filtered Text Chunks]
    GraphTraversal --> AssembledGraph[Structured Knowledge Graph Context]
    
    AssembledText --> ContextFusion[Context Fusion Engine]
    AssembledGraph --> ContextFusion
    
    ContextFusion --> PromptAssemble[Assemble System Prompt + Grounded Context + History]
    
    PromptAssemble --> LLMGeneration[LLM Streamer<br/>OpenAI / Mistral / Groq]
    
    LLMGeneration --> StreamOutput
    StreamOutput --> PersistSession[(Persist User & Assistant Messages<br/>to PostgreSQL chat_messages)]
    StreamOutput --> RecordUsage[(Add estimated tokens to<br/>tenants.current_month_tokens)]
```

---

## 4. Relational Database Schema (`PostgreSQL 16`)

The schema is defined with SQLAlchemy models (`src/models.py`); `src/database.py` creates missing tables and adds missing columns at startup (there is no Alembic). The tables are:

### `tenants` Table
Represents isolated corporate organizations, including their token budget.
| Column | Type | Constraints | Description |
|---|---|---|---|
| `id` | `Integer` | `PRIMARY KEY` | Organization identifier |
| `name` | `String` | `UNIQUE`, Not Null | Organization name |
| `slug` | `String` | `UNIQUE`, Not Null | URL-safe name |
| `status` | `String` | | `'active'` or `'suspended'` |
| `join_code` | `String` | | Code employees use to join |
| `superadmin_user_id` | `Integer` | `FOREIGN KEY(users.id) ON DELETE SET NULL` | Organization owner |
| `allowed_domains` | `Text` | | Email domains for SSO auto-routing |
| `monthly_token_budget` | `Integer` | Default: `500000` | Monthly token cap |
| `current_month_tokens` | `Integer` | Default: `0` | Tokens used this month (estimate) |
| `budget_reset_at` | `DateTime` | | Start of the current budget month |
| `created_at` | `DateTime` | | Creation timestamp |

### `users` Table
Stores user accounts, roles, and organization tenancy.
| Column | Type | Constraints | Description |
|---|---|---|---|
| `id` | `Integer` | `PRIMARY KEY` | User identifier |
| `tenant_id` | `Integer` | | Associated organization |
| `username` | `String` | `UNIQUE` | Login handle |
| `hashed_password` | `String` | | Bcrypt hash |
| `role` | `String` | | `'superadmin'`, `'admin'`, `'editor'`, `'user'` |
| `is_platform_admin`| `Boolean` | Default: `False` | Platform superuser flag (cross-tenant audit) |
| `email` | `String` | | Email address |
| `auth_provider` | `String` | Default: `'local'` | `local`, or the social / SSO provider used |
| `oauth_id` | `String` | | Provider's user ID |
| `avatar_url` | `Text` | | Profile picture URL |
| `created_at` | `DateTime` | | Registration timestamp |

### `chat_sessions` Table
Persists multi-chat conversation threads per tenant and user.
| Column | Type | Constraints | Description |
|---|---|---|---|
| `id` | `Integer` | `PRIMARY KEY`, Index | Unique session identifier |
| `tenant_id` | `Integer` | `FOREIGN KEY(tenants.id)`, Index | Tenant boundary |
| `user_id` | `Integer` | `FOREIGN KEY(users.id)`, Index | Owner user identifier |
| `title` | `String(255)` | Default: `'New Chat'` | Conversation thread title |
| `created_at` | `DateTime` | Default: `utcnow` | Creation timestamp |

### `chat_messages` Table
Stores individual turns within a conversation thread.
| Column | Type | Constraints | Description |
|---|---|---|---|
| `id` | `Integer` | `PRIMARY KEY`, Index | Unique message identifier |
| `session_id` | `Integer` | `FOREIGN KEY(chat_sessions.id)`, Index | Parent conversation thread |
| `role` | `String(32)` | Not Null | Turn speaker: `'user'` or `'assistant'` |
| `content` | `Text` | Not Null | Full text or Markdown content |
| `sources_json` | `Text` | Nullable | Citations shown with an assistant answer |
| `timestamp` | `DateTime` | Default: `utcnow` | Message timestamp |

### `access_requests` Table
Tracks user requests for elevated privilege tiers within a tenant.
| Column | Type | Constraints | Description |
|---|---|---|---|
| `id` | `Integer` | `PRIMARY KEY`, Index | Unique request identifier |
| `tenant_id` | `Integer` | `FOREIGN KEY(tenants.id)`, Index | Organization boundary |
| `user_id` | `Integer` | `FOREIGN KEY(users.id)`, Index | Requesting user identifier |
| `requested_role` | `String(32)` | Not Null | Target role (`'editor'` or `'admin'`) |
| `status` | `String(32)` | Default: `'pending'` | Status: `'pending'`, `'approved'`, `'rejected'` |
| `created_at` | `DateTime` | Default: `utcnow` | Request submission timestamp |

### `activity_logs` Table
Tenant audit log, exportable as CSV by admins.
| Column | Type | Constraints | Description |
|---|---|---|---|
| `id` | `Integer` | `PRIMARY KEY` | Log entry identifier |
| `tenant_id` | `Integer` | `FOREIGN KEY(tenants.id) ON DELETE CASCADE` | Tenant boundary |
| `user_id` | `Integer` | `FOREIGN KEY(users.id) ON DELETE SET NULL` | Acting user |
| `action` / `category` | `String` | | What happened |
| `description` / `details` | `Text` | | Human-readable text and extra data |
| `timestamp` | `DateTime` | | When it happened |

### `pending_transfers` Table
Two-step tenant ownership (SuperAdmin) transfers.
| Column | Type | Constraints | Description |
|---|---|---|---|
| `id` | `Integer` | `PRIMARY KEY` | Transfer identifier |
| `tenant_id` | `Integer` | `FOREIGN KEY(tenants.id) ON DELETE CASCADE` | Tenant |
| `from_user_id` / `to_user_id` | `Integer` | `FOREIGN KEY(users.id) ON DELETE CASCADE` | Current and new owner |
| `status` | `String` | | Transfer state |
| `created_at` / `expires_at` | `DateTime` | | Validity window |

### `tenant_sso_configs` Table
Per-tenant SSO settings: `idp_type`, `is_enabled`, `enforce_sso`, SAML IdP entity ID / SSO URL / X.509 certificate / metadata XML, OIDC issuer / client ID / client secret / scopes, `allowed_domains`, `default_role`, and `role_mapping_json`.

Documents have no table of their own: the document list comes from chunk metadata in ChromaDB and the files in storage.

### `knowledge_nodes` Table
Persists Knowledge Graph entities extracted from ingested enterprise documents.
| Column | Type | Constraints | Description |
|---|---|---|---|
| `id` | `Integer` | `PRIMARY KEY`, Index | Node surrogate ID |
| `tenant_id` | `Integer` | `FOREIGN KEY(tenants.id) ON DELETE CASCADE` | Strict tenant partition |
| `entity_id` | `String(128)`| Not Null, Index | Normalized alphanumeric entity slug |
| `name` | `String(255)`| Not Null | Human-readable entity name |
| `entity_type` | `String(64)` | Not Null, Index | Entity category (`INCIDENT`, `SYSTEM`, `POLICY`, etc.) |
| `description` | `Text` | Nullable | Contextual entity description |
| `source_documents`| `JSON` | Not Null | Array of contributing document filenames |
| `properties_json` | `JSON` | Not Null | Extracted properties & metadata |
| `created_at` | `DateTime` | Default: `utcnow` | Extraction timestamp |

### `knowledge_edges` Table
Persists directed semantic relationships between Knowledge Graph entities.
| Column | Type | Constraints | Description |
|---|---|---|---|
| `id` | `Integer` | `PRIMARY KEY`, Index | Edge surrogate ID |
| `tenant_id` | `Integer` | `FOREIGN KEY(tenants.id) ON DELETE CASCADE` | Strict tenant partition |
| `source_entity_id`| `String(128)`| Not Null, Index | Outgoing entity identifier |
| `target_entity_id`| `String(128)`| Not Null, Index | Incoming entity identifier |
| `relation_type` | `String(64)` | Not Null, Index | Directed relation (`AFFECTS`, `GOVERNS`, etc.) |
| `weight` | `Float` | Default: `1.0` | Relationship frequency / importance weight |
| `context_snippet` | `Text` | Nullable | Document excerpt evidencing the relationship |
| `source_document` | `String(255)`| Not Null | Source document name |
| `properties_json` | `JSON` | Not Null | Extracted relationship properties |
| `created_at` | `DateTime` | Default: `utcnow` | Extraction timestamp |

---

## 5. Multi-Tenant Vector & Storage Isolation Scheme

### ChromaDB Chunk Metadata Schema:
All document chunks reside in the standalone ChromaDB `knowledge_base` collection with strict tenant and access partitioning:
```json
{
  "chunk_id": "t1_g_company_policy_chunk_0003",
  "source": "company_policy.pdf",
  "page": 2,
  "tenant_id": 1,
  "user_id": 4,
  "is_global": 1,
  "is_summary": false,
  "file_type": ".pdf"
}
```

### Retrieval Filter Predicates:
Every query enforces tenant isolation at the vector engine level:
```python
# General tenant query (member's personal docs + tenant global docs):
where_filter = {
    "$and": [
        {"tenant_id": current_user.tenant_id},
        {
            "$or": [
                {"user_id": current_user.id},
                {"is_global": 1}
            ]
        }
    ]
}

# Tagged document query (@global_doc or !personal_doc):
where_filter = {
    "$and": [
        {"tenant_id": current_user.tenant_id},
        {"source": target_filename},
        {
            "$or": [
                {"user_id": current_user.id},
                {"is_global": 1}
            ]
        }
    ]
}
```

### Document Storage Paths:
With the deployed `STORAGE_BACKEND=local`, files live under `KB_DATA_ROOT/data/uploads/` on the host:
- **Global enterprise documents:** `uploads/tenant_{tenant_id}/{sanitized_filename}`
- **Personal documents:** `uploads/tenant_{tenant_id}/personal/{user_id}/{sanitized_filename}`

The optional S3 backend (`STORAGE_BACKEND=s3`) uses the same tenant separation as object keys.

---

## 6. Multi-Tenant Knowledge Graph Engine

The Knowledge Graph combines sub-millisecond in-memory graph traversals with persistent relational durability:

1. **Storage Topology:**
   - **Persistence:** PostgreSQL `knowledge_nodes` and `knowledge_edges` tables.
   - **In-Memory Store:** `NetworkXGraphStore` maintaining thread-safe `networkx.MultiDiGraph` instances per tenant. Graphs are lazy-loaded upon first tenant query and kept synchronized on writes.
2. **Entity Types & Relationships:**
   - Recognized entity classes: `INCIDENT`, `SYSTEM`, `POLICY`, `DEPARTMENT`, `ORGANIZATION`, `METRIC`, `PERSON`.
   - Directed relationship types: `AFFECTS`, `GOVERNS`, `RESOLVED`, `MANDATES`, `REPORTED`, `OPERATES`.
3. **Multi-Hop Traversal Algorithm:**
   - Query entities matched against graph nodes (exact ID, then substring match).
   - BFS ego-subgraph search up to `GRAPH_MAX_HOPS` (default: 2 hops), capped at 25 nodes in the chat query path (`src/graph/fusion.py`).
   - When the cap is reached, the seeds and the highest-degree nodes are kept.
4. **Cascade Deletion:**
   - Deleting a document purges all associated edges and prunes orphaned nodes from both memory and PostgreSQL.
   - Deleting or offboarding a tenant cascades to all nodes and edges via PostgreSQL foreign key constraints.

---

## 7. Observability, Telemetry & Cost Governance

1. **Tracing (`src/telemetry.py`):**
   - `RAGTrace` and `TelemetrySpan` record spans for retrieval stages, graph traversal and LLM generation, and send them to **Langfuse** when `LANGFUSE_PUBLIC_KEY` / `LANGFUSE_SECRET_KEY` are set. Without keys, tracing is a no-op.
2. **Tenant Token Accounting:**
   - Token use is estimated with tiktoken and added to `tenants.current_month_tokens`; the counter resets at the start of each month (`budget_reset_at`).
3. **Hard Monthly Budget Caps:**
   - When `current_month_tokens >= monthly_token_budget` (default 500,000), `/query` returns `HTTP 402 Payment Required`. Platform admins are exempt and can change a tenant's budget or reset its usage.
4. **CSV Exports:**
   - Tenant admins: `GET /admin/activity/export`. Platform admins: `GET /platform/export/csv`.
5. **Health:**
   - `GET /health` (liveness) and `GET /ready` (dependency checks). Every Compose service has a Docker health check; the backend's uses `scripts/healthcheck.py`.

---

## 8. Multi-Provider LLM & Embedding Compatibility

| Configuration (`LLM_PROVIDER`) | Generator LLM | Embedding Model | Vector Dimension |
|---|---|---|---|
| `groq` (Default) | `openai/gpt-oss-120b` | Local `all-MiniLM-L6-v2` (ONNX Runtime) | 384 |
| `openai` | `gpt-4o-mini` | `text-embedding-3-small` | 1536 |
| `mistral` | `mistral-small-latest` | `mistral-embed` | 1536 |

> [!IMPORTANT]
> When switching `LLM_PROVIDER` between models with different embedding dimensions (e.g. OpenAI 1536 $\leftrightarrow$ Groq 384), the vector index must be cleared and re-indexed to prevent dimension mismatch errors.
