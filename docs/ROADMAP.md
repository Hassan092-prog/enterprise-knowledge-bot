# Strategic Engineering Roadmap & Milestones

**Project:** Enterprise Knowledge Bot  
**Version:** 2.0 (PostgreSQL + Standalone ChromaDB + Celery + Next.js 15)  
**Status:** Production-Ready Core, Scaling to Enterprise Cloud

---

## 🧭 Milestone Progress Overview

| Phase | Milestone Name | Focus Area | Status |
|:---:|---|---|:---:|
| **Phase 1** | **Multi-Format Ingestion Engine** | PDF + OCR, DOCX, TXT, CSV parsing | ✅ **Completed** |
| **Phase 2** | **Hybrid Vector Store Architecture** | ChromaDB, BM25, and metadata indexing | ✅ **Completed** |
| **Phase 3** | **Tabular Data Agent & Routing** | In-memory Pandas agent for CSV math | ✅ **Completed** |
| **Phase 4** | **Generation & Precise Citations** | LangChain prompt chains, executive summaries | ✅ **Completed** |
| **Phase 5** | **Relational Migration & Auth** | PostgreSQL 15, JWT authentication, sessions | ✅ **Completed** |
| **Phase 6** | **Next.js 15 Streaming Frontend** | React 19, Markdown SSE streaming, mentions | ✅ **Completed** |
| **Phase 7** | **Advanced Retrieval & Worker Scaling** | Standalone ChromaDB, Celery + Redis, RRF, CrossEncoder, MMR, 3-tier RBAC | ✅ **Completed** |
| **Phase 8** | **Ingestion Transparency & Polling** | Real-time upload status & task polling | ✅ **Completed** |
| **Phase 9** | **Distributed Object Storage (MinIO/S3)** | Decoupled cloud document storage & presigned URLs | ✅ **Completed** |
| **Phase 10** | **Graph RAG & Knowledge Graph Engine** | Multi-tenant NetworkX/PostgreSQL Graph Store & Subgraph Fusion | ✅ **Completed** |
| **Phase 11** | **Observability & Cost Governance** | OpenTelemetry spans, tenant token accounting & budget caps | ✅ **Completed** |
| **Phase 12** | **Enterprise SSO & SAML / OAuth2** | Corporate Identity Providers (Okta / Azure AD / OIDC) | ✅ **Completed** |
| **Phase 13** | **Native Linux Migration & Resource Optimization** | Nginx Reverse Proxy + Systemd User Units (9 GB storage reclaimed) | ✅ **Completed** |
| **Phase 14** | **Backup & Disaster Recovery** | Nightly systemd backups & verified restore drill | ✅ **Completed** |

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

### Phase 9: Distributed Object Storage (MinIO / S3) ✅ Completed
**Problem Statement:**  
Document files were originally written to local disk directories (`data/uploads`) mounted via Docker volumes, creating brittle coupling in multi-node cloud environments.

**Delivered Capabilities:**
1. **S3 / MinIO Storage Backend:**
   - Abstracted storage behind a pluggable `StorageProvider` interface (`LocalStorageProvider`, `S3StorageProvider`).
   - Added MinIO container (`knowledge-bot-minio`, ports `9010`/`9011`) with AWS SDK S3 client compatibility.
2. **Multi-Tenant Canonical Storage Paths:**
   - Documents segregated under `tenants/{tenant_id}/users/{user_id}/{filename}` and `tenants/{tenant_id}/global/{filename}`.
3. **Presigned Upload & Download URLs:**
   - Fast, secure file streaming and direct browser downloads via authenticated presigned GET/PUT URLs.
4. **Data Migration Tooling:**
   - Executable migration script (`scripts/migrate_local_to_s3.py`) with dry-run verification and automatic cascade deletion.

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
1. **OpenTelemetry Telemetry & Tracing:**
   - `TelemetryMeter` emitting structured tracing spans across RAG query pipelines, retrieval stages, and LLM completions.
2. **Multi-Tenant Token Accounting:**
   - `TenantUsage` table tracking prompt, completion, and total tokens per tenant.
3. **Hard Monthly Budget Caps:**
   - Dynamic monthly budget caps per tenant with automated `HTTP 402 Payment Required` rejection upon budget exhaustion.
4. **Usage Export & Monitoring:**
   - Admin CSV telemetry exporter (`/telemetry/export`) and tenant usage breakdown metrics.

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
   - Added Check 24 to `knowledge-bot/scripts/verify_multi_tenancy.py` (24/24 diagnostic checks passed).
   - Dedicated unit test suite in `knowledge-bot/tests/test_sso.py` (8/8 tests passed; full test suite: 29/29 passed (at the time of Phase 12)).

---

### Phase 13: Native Linux Production Migration & Resource Optimization ✅ Completed
**Problem Statement:**  
Running all 7 services inside Docker containers incurred heavy multi-gigabyte storage overhead (base OS image layers, build caches, and virtualized filesystems) consuming over 71% (78 GB) of host disk space. Furthermore, internal Docker bridge proxying caused latency overhead on database, ChromaDB, and MinIO storage operations.

**Delivered Capabilities:**
1. **Native Host Runtimes:**
   - Deployed CPU-optimized PyTorch (`torch-2.15.0+cpu`) in a dedicated Python 3.12 virtualenv, eliminating 4GB+ of unnecessary CUDA dependencies.
   - Deployed native Node.js v22 standalone build for Next.js 15 with `@tailwindcss/oxide-linux-x64-gnu`.
   - Extracted exact-match MinIO static binary into `/home/hassan/.local/bin/minio`.
   - Wired native Redis 7 on `127.0.0.1:6379`.
2. **Systemd User Units (`~/.config/systemd/user/`):**
   - Configured non-root systemd units: `knowledge-bot-backend.service`, `knowledge-bot-worker.service`, `knowledge-bot-frontend.service`, `knowledge-bot-chroma.service`, `knowledge-bot-minio.service`.
   - Activated user lingering (`/var/lib/systemd/linger/hassan`) ensuring services start on boot and remain active across session logouts.
3. **Nginx Reverse Proxy & SSL Integration:**
   - Configured `/etc/nginx/sites-available/knowledge.alphalabs.nurexia.co` with Let's Encrypt TLS:
     - `/` &rarr; `http://127.0.0.1:3000` (Next.js Standalone).
     - `/api/` &rarr; `http://127.0.0.1:8000/` (FastAPI) with `proxy_buffering off;` and `proxy_read_timeout 86400s;` for SSE streaming.
4. **Bug Hardening & Performance Gains:**
   - Resolved Celery result backend exception deserializer crash (`KeyError: 'exc_type'`) by changing reserved `FAILURE` state to `FAILED`.
   - Resolved Next.js DNS timeout stalls (`http://backend:8000`) by targeting loopback `127.0.0.1:8000`.
   - Corrected MinIO root-owned volume permissions to UID `1000:1000`.
   - Database latency dropped to **1.39 ms**, Redis to **0.99 ms**, ChromaDB to **3.27 ms**, and MinIO storage to **3.38 ms**.
5. **Storage Reclaimed:**
   - Removed project containers and images, freeing **9 GB of disk space** (disk usage dropped from 71% to 63%, leaving 42 GB free).
   - Server safety preserved: other Docker containers (`portfolio`, `twentycrm`, `taskmanager`, `ai-validation`) were completely untouched.

---

### Phase 14: Backup & Disaster Recovery ✅ Completed
*(Completed: Nightly automated backups & non-destructive restore drill)*
1. **Automated Nightly Backup Script (`scripts/backup/kb_backup.sh`):**
   - Backs up PostgreSQL (`chatdb.dump` via `pg_dump -Fc` + `~/.pgpass`), Redis (`redis.rdb` via `redis-cli --rdb`), MinIO (`minio.tar.gz`), ChromaDB (`chroma.tar.gz` with brief stop/restart and `EXIT` trap safety; 3s observed downtime), and runtime systemd/Nginx/`.env.production` configs into `~/backups/knowledge-bot/<YYYY-MM-DD_HHMM>/` (mode `0700`).
   - Generates `MANIFEST.txt` with byte sizes, SHA-256 checksums, and a trailing `SUCCESS` line, and enforces 7-day retention while always keeping the newest backup.
2. **Systemd Timer Automation (`scripts/backup/systemd/`):**
   - Installed `knowledge-bot-backup.service` and `knowledge-bot-backup.timer` (`OnCalendar=*-*-* 03:30:00`, `Persistent=true`, `RandomizedDelaySec=300`) under `~/.config/systemd/user/`.
3. **Non-Destructive Restore Drill (`scripts/backup/kb_restore_drill.sh`):**
   - Refuses `chatdb` as target; verifies `MANIFEST.txt` SHA-256 checksums and `SUCCESS` marker, restores `chatdb.dump` into scratch database `kb_restore_drill` (verified matching row counts across `tenants`, `users`, `chat_sessions`, `chat_messages`, `knowledge_nodes`, `knowledge_edges`, `tenant_sso_configs`), checks `redis.rdb` with `redis-check-rdb` (77 keys), verifies MinIO object count/bytes (12 files, 33,444 bytes), checks Chroma SQLite `PRAGMA integrity_check=ok` and `embeddings` count (83, matching live Chroma), and drops `kb_restore_drill` + `/tmp/kb-restore-drill` on exit.

---

## 🛠️ Verification & Next Steps

All 13 core engineering phases have been implemented and verified with passing unit tests (63/63 passed), multi-tenancy diagnostic checks (24/24 passed), live ingestion benchmarks (3.72s), and live LLM streaming. Security hardening passes completed since Phase 13 include SAML replay/XSW protection, OIDC CSRF/nonce fail-closed validation, task-ownership IDOR protection, Knowledge Graph rate limits and token budget enforcement, and production exception masking. All future initiatives require explicit user authorization before execution.
