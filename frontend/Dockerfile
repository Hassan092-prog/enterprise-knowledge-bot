# syntax=docker/dockerfile:1.7
# Build on Debian (glibc) so the pinned Tailwind oxide gnu binary works;
# run on Alpine. The standalone output is plain JS (no next/image / sharp).

# ---------- deps ----------
FROM node:22-slim AS deps
WORKDIR /app
COPY package.json package-lock.json ./
RUN npm ci --no-audit --no-fund

# ---------- build ----------
FROM node:22-slim AS builder
WORKDIR /app
ENV NEXT_TELEMETRY_DISABLED=1
# Server-only: the /api rewrite target, baked into the server routes manifest.
# Deliberately NOT a NEXT_PUBLIC_ variable, so it never reaches browser code.
ARG BACKEND_INTERNAL_URL=http://backend:8000/:path*
ENV BACKEND_INTERNAL_URL=${BACKEND_INTERNAL_URL}
COPY --from=deps /app/node_modules ./node_modules
COPY . .
RUN npm run build
# Guard: the internal Docker hostname must not appear in any browser asset.
RUN if grep -rl "backend:8000" .next/static; then echo "internal URL leaked into client bundle" >&2; exit 1; fi

# ---------- runtime ----------
FROM node:22-alpine AS runner
WORKDIR /app
ENV NODE_ENV=production NEXT_TELEMETRY_DISABLED=1 PORT=3000 HOSTNAME=0.0.0.0
# Files stay root-owned (read-only for the app user); .next/cache is a tmpfs at runtime.
COPY --from=builder /app/public ./public
COPY --from=builder /app/.next/standalone ./
COPY --from=builder /app/.next/static ./.next/static
# 'node' is uid/gid 1000 in the official image.
USER node
EXPOSE 3000
CMD ["node", "server.js"]
