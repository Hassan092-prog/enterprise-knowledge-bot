# Strategic Engineering Roadmap & Milestones

**Project:** Enterprise Knowledge Bot  
**Version:** 2.0 (PostgreSQL 16 + ChromaDB 0.5.20 + Celery + Next.js 15, Docker Compose)  
**Status:** Deployed on a single server as a hardened Docker Compose stack

---

## 🧭 Milestone Progress Overview

| Phase | Milestone Name | Focus Area | Status |
|:---:|---|---|:---:|
| **Phase 1** | **Multi-Format Ingestion Engine** | PDF + OCR, DOCX, TXT, CSV parsing | ✅ **Completed** |
| **Phase 2** | **Hybrid Vector Store Architecture** | ChromaDB, BM25, and metadata indexing | ✅ **Completed** |
| **Phase 3** | **Tabular Data Agent & Routing** | In-memory Pandas agent for CSV math | ✅ **Completed** |
| **Phase 4** | **Generation & Precise Citations** | LangChain prompt chains, executive summaries | ✅ **Completed** |
| **Phase 5** | **Relational Migration & Auth** | PostgreSQL, JWT authentication, sessions | ✅ **Completed** |
| **Phase 6** | **Next.js 15 Streaming Frontend** | React 19, streamed Markdown answers, mentions | ✅ **Completed** |
| **Phase 7** | **Advanced Retrieval & Worker Scaling** | Standalone ChromaDB, Celery + Redis, RRF, CrossEncoder, MMR, 3-tier RBAC | ✅ **Completed** |
| **Phase 8** | **Ingestion Transparency & Polling** | Real-time upload status & task polling | ✅ **Completed** |
| **Phase 9** | **Pluggable Document Storage** | Storage provider interface; S3/MinIO backend available, local storage deployed | ✅ **Completed** |
| **Phase 10** | **Graph RAG & Knowledge Graph Engine** | Multi-tenant NetworkX/PostgreSQL Graph Store & Subgraph Fusion | ✅ **Completed** |
| **Phase 11** | **Observability & Cost Governance** | Tracing spans (Langfuse), tenant token accounting & budget caps | ✅ **Completed** |
| **Phase 12** | **Enterprise SSO & SAML / OAuth2** | Corporate Identity Providers (Okta / Azure AD / OIDC) | ✅ **Completed** |
| **Phase 13** | **Backup & Disaster Recovery** | Nightly backups & non-destructive restore drill | ✅ **Completed** |
| **Phase 14** | **Hardened Docker Deployment & Operations** | Docker Compose stack, host nginx, ONNX models, monthly rebuild & audit | ✅ **Completed** |

---

## 🎯 Milestone Specifications & Delivery Summary

### Phase 8: Ingestion Transparency & Task Polling ✅ Completed
**Problem Statement:**  
Previously, `/upload` queued an asynchronous Celery task and immediately returned a `task_id`. However, the frontend immediately displayed a success toast and called `fetchDocuments()`, creating a race condition where the document had not yet been processed by the worker.

**Delivered Capabilities:**
1. **Backend Status Endpoint (`/tasks/{task_id}`):**
   - FastAPI route querying Celery's `AsyncResult` returning status (`PENDING`, `PROGRESS`, `SUCCESS`, `FAILED`) and stage metadata. Intermediate worker failures use the custom `FAILED` state, because the reserved Celery `FAILURE` state with custom metadata crashes the Redis result deserializer.
2. **Worker Progress Reporting:**
   - Updated `process_document` in `src/worker.py` to record step-by-step progress states: `Parsing` $\rightarrow$ `Chunking` $\rightarrow$ `Summarizing` $\rightarrow$ `Embedding` $\rightarrow$ `Indexed`.
3. **Frontend Ingestion Stepper:**
   - Real-time polling badge in `frontend/app/page.tsx` displaying live stage progression and auto-refreshing the document list upon completion.

---

### Phase 9: Pluggable Document Storage ✅ Completed
**Problem Statement:**  
Document files were originally written to local disk directories (`data/uploads`) mounted via Docker volumes, creating brittle coupling in multi-node cloud environments.

**Delivered Capabilities:**
1. **Storage Provider Interface (`src/storage.py`):**
   - Abstracted storage behind a pluggable `StorageProvider` interface (`LocalStorageProvider`, `S3StorageProvider`), selected by `STORAGE_BACKEND`.
   - The deployed stack uses `STORAGE_BACKEND=local` (files under the host data folder). The S3 provider works with MinIO or AWS S3 but is not deployed.
2. **Multi-Tenant Canonical Storage Paths:**
   - Documents segregated under `tenants/{tenant_id}/users/{user_id}/{filename}` and `tenants/{tenant_id}/global/{filename}`.
3. **Downloads:**
   - Authenticated downloads through `/documents/{filename}/download`; with the S3 backend, presigned URLs.
4. **Data Migration Tooling:**
   - `knowledge-bot/scripts/migrate_uploads_to_minio.py` copies local uploads into S3/MinIO, with a dry-run mode, for a future switch to the S3 backend.

---

### Phase 10: Graph RAG & Knowledge Graph Engine ✅ Completed
**Problem Statement:**  
Pure vector similarity struggles with multi-hop relationships across enterprise documents (e.g., cross-departmental incident impacts, compliance policies, and organizational hierarchy).

**Delivered Capabilities:**
1. **Relational Graph Schema:**
   - PostgreSQL persistence with `KnowledgeNode` and `KnowledgeEdge` tables enforcing `tenant_id` foreign key isolation with `ON DELETE CASCADE`.
2. **Multi-Tenant NetworkX Graph Store:**
   - High-performance in-memory `MultiDiGraph` with lazy loading from PostgreSQL, atomic bulk indexing, BFS multi-hop traversals, degree centrality ranking, and orphan node pruning.
3. **Entity & Relation Extraction:**
   - Hybrid rule-based + LLM extraction identifying 7 enterprise entity types (`INCIDENT`, `SYSTEM`, `POLICY`, `DEPARTMENT`, `ORGANIZATION`, `METRIC`, `PERSON`) and directed relations (`AFFECTS`, `GOVERNS`, `RESOLVED`, `MANDATES`, etc.).
4. **Hybrid Vector + Graph Fusion Retriever:**
   - Seed query entity extraction $\rightarrow$ ego-subgraph traversal $\rightarrow$ structured Markdown synthesis and citation metadata (`is_graph: True`).
5. **Admin Knowledge Graph Explorer UI:**
   - Interactive Knowledge Graph visualization tab in `/admin` with live metrics, entity search, hop depth selector, entity node explorer, and link inspector.

---

### Phase 11: Production Observability & Cost Governance ✅ Completed
**Problem Statement:**  
Enterprise production operations require fine-grained visibility into token usage, cost per tenant, query response latencies, and hard spending caps to prevent budget overruns.

**Delivered Capabilities:**
1. **Tracing (`src/telemetry.py`):**
   - `RAGTrace` / `TelemetrySpan` record spans across retrieval stages and LLM generations, and send them to Langfuse when `LANGFUSE_*` keys are set.
2. **Multi-Tenant Token Accounting:**
   - Token usage (tiktoken estimate) kept per tenant in `tenants.current_month_tokens`, reset monthly via `budget_reset_at`.
3. **Hard Monthly Budget Caps:**
   - `tenants.monthly_token_budget` (default 500,000) with `HTTP 402 Payment Required` once it is used up; platform admins are exempt.
4. **Usage Export & Monitoring:**
   - Tenant activity CSV export (`/admin/activity/export`) and cross-tenant platform export (`/platform/export/csv`).

---

### Phase 12: Enterprise Single Sign-On (SSO) & SAML / OAuth2 ✅ Completed
**Problem Statement:**  
Enterprise organizations require single sign-on tied to corporate identity providers (Google Workspace, Microsoft Entra ID / Azure AD, Okta, Ping Identity) rather than standalone username/password credentials. Furthermore, enterprise security teams mandate corporate directory group synchronization, domain auto-routing, emergency session revocation, and SAML 2.0 assertions with X.509 signature verification.

**Delivered Capabilities:**
1. **Multi-Tenant SSO Model (`TenantSSOConfig`):**
   - Per-tenant SSO configuration stored in PostgreSQL (`tenant_sso_configs`) supporting SAML 2.0, OpenID Connect (OIDC), Okta, Entra ID, and Google Workspace.
   - Dynamic enforcement toggle (`enforce_sso`) disabling password login for corporate members to guarantee IdP compliance.
2. **Native SAML 2.0 Service Provider (SP) Engine:**
   - Pure-Python SAML 2.0 SP engine (`src/sso/saml.py`) utilizing `cryptography.x509` and `PKCS1v15` for signature validation without brittle C-bindings.
   - SP Metadata generation (`/auth/sso/saml/metadata`), deflated/base64 AuthnRequest builder (`/auth/sso/saml/login`), and ACS endpoint (`/auth/sso/saml/acs`) with fast-track XML metadata parsing (`/admin/sso/config`).
3. **Enterprise OIDC Engine:**
   - Dynamic `.well-known/openid-configuration` discovery, PKCE/state-protected authorization URL generation, and code exchange (`/auth/sso/oidc/authorize`, `/auth/sso/oidc/callback`).
4. **Corporate Directory Group to RBAC Role Mapping:**
   - `RoleMappingEngine` (`src/sso/base.py`) automatically maps IdP directory group claims (e.g., `IT-Security`, `Technical-Writers`) to application RBAC roles (`admin`, `editor`, `user`) with priority tiering (`admin > editor > user`).
5. **Zero-Friction Corporate Domain Auto-Discovery:**
   - `/auth/sso/discover?email=user@company.com` automatically resolves tenant configuration, matches allowed domains, and outputs the direct IdP login URL.
6. **Centralized Redis Session Revocation & Token Blacklist:**
   - High-performance session revocation engine (`src/sso/revocation.py`) backing `/auth/sso/revoke` and `/auth/logout`.
   - Invalidation by JTI or user/tenant revocation timestamp (`is_token_blacklisted`, `is_session_revoked`) integrated into `api/dependencies.py:get_current_user`.
7. **Enterprise Admin UI & Login Experience:**
   - **Frontend Login (`frontend/app/login/page.tsx`):** Seamless toggle between Credentials and Enterprise SSO with instant work email domain discovery.
   - **Auth Callback Handler (`frontend/app/auth/callback/page.tsx`):** Unified callback processing for OAuth2, SAML ACS redirects, and OIDC tokens.
   - **Admin Console (`frontend/app/admin/page.tsx`):** Dedicated "SSO & Directory Sync" tab with IdP metadata paste/upload, ACS endpoints copy tool, role mapping editor, and emergency session revocation.
8. **Automated Verification & Diagnostics:**
   - Added SSO checks to `knowledge-bot/scripts/verify_multi_tenancy.py`.
   - Dedicated unit test suite in `knowledge-bot/tests/test_sso.py`.

---

### Phase 13: Backup & Disaster Recovery ✅ Completed
1. **Nightly Backup Script (`scripts/backup/kb_backup.sh`):**
   - Backs up PostgreSQL (`chatdb.dump` via `pg_dump -Fc` inside the `db` container, checked with `pg_restore --list`), Redis (`redis.rdb`), ChromaDB (`chroma.tar.gz`, container paused for a few seconds), uploaded documents (`data.tar.gz`), and `config/` (`.env`, `docker-compose.yml`) into `/mnt/SG1T/backups/knowledge-bot/<YYYY-MM-DD_HHMMSS>/` (mode `0700`).
   - Writes `MANIFEST.txt` with SHA-256 checksums and a trailing `SUCCESS` line; keeps 7 days; refuses to run if the backup disk is not mounted.
2. **Systemd Timer (`scripts/backup/systemd/`):**
   - System units `knowledge-bot-backup.service` and `knowledge-bot-backup.timer` (03:00 India time = 21:30 UTC, `Persistent=true`, `RandomizedDelaySec=300`).
3. **Non-Destructive Restore Drill (`scripts/backup/kb_restore_drill.sh`):**
   - Refuses `chatdb` as a target; verifies the manifest, restores `chatdb.dump` into the scratch database `kb_restore_drill` and compares row counts for every table, checks `redis.rdb` with `redis-check-rdb`, compares the restored documents with the live data folder, checks the Chroma SQLite file with `PRAGMA integrity_check` and compares its embeddings count with live ChromaDB, then drops the scratch database and work folder.

---

### Phase 14: Hardened Docker Deployment & Operations ✅ Completed
1. **Docker Compose Stack (`docker-compose.yml`):**
   - Six services: `frontend`, `backend`, `worker`, `redis`, `chromadb`, `db` (PostgreSQL 16).
   - Every container: non-root user, read-only root filesystem, `cap_drop: ALL`, `no-new-privileges`, CPU / memory / pids limits, health checks.
   - Only `frontend` (3000) and `backend` (8000) are published, on `127.0.0.1`. Databases sit on an internal network with no internet access; Redis requires a password.
2. **Host nginx Front Door (`deploy/nginx/`):**
   - `/` to the frontend and `/api/` to the backend, with buffering off for streamed answers; optional HTTP basic-auth gate (`LOGIN-GATE.md`).
   - The backend trusts `X-Forwarded-For` only from the pinned Docker `web` subnet.
3. **Lean Images:**
   - Local embedding and cross-encoder models run on ONNX Runtime instead of PyTorch, which keeps the backend image small.
4. **Supply-Chain Hygiene:**
   - Pinned, upgraded dependencies; Dependabot for pip, npm, Docker and GitHub Actions.
   - Monthly rebuild & audit (`scripts/maintenance/kb_monthly_rebuild.sh`, timer on the first Sunday of each month): fresh images, offline import checks, `pip-audit` / `npm audit`, smoke tests, and automatic rollback to the previous images on failure.

---

## 🛠️ Verification & Next Steps

- **Unit tests:** 62 passed (run in a throwaway container from the backend image; see the README). `tests/test_rag_evaluation.py` needs a live LLM key and is run separately.
- **Backups:** nightly backups verified by the restore drill.
- Security hardening completed along the way includes SAML replay/XSW protection, OIDC CSRF/nonce validation, task-ownership IDOR protection, Knowledge Graph rate limits, token budget enforcement, and production error masking.
- All future initiatives require explicit user authorization before execution.
