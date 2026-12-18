# Knowledge Bot Frontend Web Application

The Next.js 15 enterprise web client for the Enterprise Knowledge Bot, built with React 19, Tailwind CSS v4, and the **Precision Dossier** design system — an anti-AI-slop design architecture combining high optical density, ruler-drawn hairlines, archival provenance citations, and live inference telemetry.

---

## 🌟 Key Features

- **Precision Dossier Design Architecture:**
  - **Zero AI-Slop Tells:** Purged all generic radial blur orbs, 3-bouncing-dot animations, and unstyled card containers.
  - **Tri-Fold Typography Discipline:** **Space Grotesk** (confident Roman display headings), **Inter** (high-legibility UI & body), and **JetBrains Mono** (monospaced citations, SQL code, and system telemetry).
  - **Calibrated OKLCH Palette:** Engineered dark graphite ground (`oklch(15.5% 0.008 255)`), 1px structural hairlines, Electric Cobalt interactive signals, Archival Brass citation chips, Emerald SQL chips, and Violet Knowledge Graph badges.
- **Real-Time Markdown Streaming:** Answers stream as a chunked `text/plain` response (sources follow a marker at the end), with live rendering of Markdown formatting, structured tables, and Prism code syntax highlighting (`react-syntax-highlighter`).
- **Knowledge Graph Visualizer & Explorer:**
  - Dedicated Knowledge Graph tab in the Admin Console (`/admin`).
  - Real-time graph metrics: total entities, relationship edges, entity types, and density.
  - Entity search with configurable BFS hop depth selector (1-3 hops).
  - Interactive entity node explorer and directed relationship link inspector with source document provenance.
  - One-click "Rebuild Knowledge Graph" trigger.
- **Graph Link Citation Badges:**
  - Distinctive purple badges (`🌐 Graph Link`) rendered alongside standard source document citations in chat responses, representing multi-hop entity connections.
- **Real-Time Ingestion Stepper:**
  - Document uploads display live background progress stepper stages (`Parsing` $\rightarrow$ `Chunking` $\rightarrow$ `Summarizing` $\rightarrow$ `Embedding` $\rightarrow$ `Indexed`) polling `/tasks/{task_id}` every second before auto-refreshing.
- **Interactive Mention Autocomplete (`@global` and `!private`):**
  - Autocomplete dropdown targeting questions or summarization prompts to specific global documents (`@file`) or private personal files (`!file`) with keyboard arrow navigation.
- **Organization Multi-Tenancy & Onboarding:**
  - Organization registration with join-code enforcement.
  - SuperAdmin organization management and ownership transfer handshakes.
  - Cross-tenant **Platform Admin Portal** (`/platform-admin`) for platform superusers.
- **Document Downloads:**
  - Download uploaded files through the authenticated `/documents/{filename}/download` endpoint.
- **Session Management Drawer:**
  - Multi-conversation support. Users can start new chats, switch between existing chat histories, rename chat titles inline, or delete past sessions with full PostgreSQL synchronization.

---

## 🛠️ Tech Stack

- **Framework:** Next.js 15 (App Router, Standalone Output)
- **UI Library:** React 19
- **Styling:** Tailwind CSS v4, PostCSS, OKLCH Tokens
- **Typography:** `Space_Grotesk`, `Inter`, `JetBrains_Mono` (`next/font/google`)
- **Markdown & Highlighting:** `react-markdown`, `remark-gfm`, `react-syntax-highlighter`
- **Icons & Badges:** `lucide-react`
- **Notifications:** `react-hot-toast`

---

## 📁 Directory Structure

```text
frontend/
├── app/
│   ├── admin/
│   │   └── page.tsx        # Admin dashboard: metrics, role approvals, global docs, Knowledge Graph tab
│   ├── auth/
│   │   └── callback/
│   │       └── page.tsx    # OAuth2 / SSO authentication callback handler
│   ├── login/
│   │   └── page.tsx        # User login form
│   ├── platform-admin/
│   │   └── page.tsx        # Cross-tenant platform superadmin dashboard
│   ├── register/
│   │   └── page.tsx        # Organization registration & employee join-code onboarding
│   ├── globals.css         # Dark theme styling, glassmorphism, OKLCH tokens
│   ├── layout.tsx          # Root layout and font configurations
│   └── page.tsx            # Main chat interface, session drawer, document manager, live stepper
├── public/                 # Static assets & icons
├── Dockerfile              # Standalone production container build
├── package.json            # Dependencies and scripts
└── tsconfig.json           # TypeScript configuration
```

---

## ⚙️ API URL Resolution

`lib/api.ts` picks the backend URL in the browser:
- **HTTPS or the public domain:** same origin, `/api` (host nginx proxies `/api/` to the backend).
- **Opened on port 3000 directly** (e.g. `http://<server-ip>:3000`): `http://<same host>:8000`.
- **Otherwise:** same origin, `/api`, which `next.config.ts` rewrites to `BACKEND_INTERNAL_URL` (`http://backend:8000` inside Docker Compose).

`NEXT_PUBLIC_API_URL` is only a server-side fallback and is normally left unset.

---

## 🚀 Running

**Production:** built and run by Docker Compose from the repository root:
```bash
docker compose up -d --build frontend
```

**Local development** (with a backend on `localhost:8000`):
1. `npm install`
2. `npm run dev`
3. Open [http://localhost:3000](http://localhost:3000).
