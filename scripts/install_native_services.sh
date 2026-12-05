#!/usr/bin/env bash
set -e

SERVICE_DIR="$HOME/.config/systemd/user"
mkdir -p "$SERVICE_DIR"

echo "Configuring ChromaDB service..."
cat << 'UNIT' > "$SERVICE_DIR/knowledge-bot-chroma.service"
[Unit]
Description=Enterprise Knowledge Bot ChromaDB Vector Service
After=network.target

[Service]
Type=simple
WorkingDirectory=/home/hassan/Documents/Hassan/coding_projects/enterprise-knowledge-bot/knowledge-bot
ExecStart=/home/hassan/Documents/Hassan/coding_projects/enterprise-knowledge-bot/knowledge-bot/venv/bin/chroma run --path /home/hassan/Documents/Hassan/coding_projects/enterprise-knowledge-bot/knowledge-bot/chroma_data --host 127.0.0.1 --port 8001
Restart=always
RestartSec=5s
TimeoutStopSec=10

[Install]
WantedBy=default.target
UNIT

echo "Configuring MinIO service..."
cat << 'UNIT' > "$SERVICE_DIR/knowledge-bot-minio.service"
[Unit]
Description=Enterprise Knowledge Bot MinIO Object Store
After=network.target

[Service]
Type=simple
Environment="MINIO_ROOT_USER=minioadmin"
Environment="MINIO_ROOT_PASSWORD=minioadmin"
WorkingDirectory=/home/hassan/Documents/Hassan/coding_projects/enterprise-knowledge-bot/knowledge-bot
ExecStart=/home/hassan/.local/bin/minio server /home/hassan/Documents/Hassan/coding_projects/enterprise-knowledge-bot/knowledge-bot/minio_data --address 127.0.0.1:9010 --console-address 127.0.0.1:9011
Restart=always
RestartSec=5s
TimeoutStopSec=10

[Install]
WantedBy=default.target
UNIT

echo "Configuring Backend service..."
cat << 'UNIT' > "$SERVICE_DIR/knowledge-bot-backend.service"
[Unit]
Description=Enterprise Knowledge Bot FastAPI Backend
After=network.target knowledge-bot-chroma.service knowledge-bot-minio.service

[Service]
Type=simple
WorkingDirectory=/home/hassan/Documents/Hassan/coding_projects/enterprise-knowledge-bot/knowledge-bot
EnvironmentFile=/home/hassan/Documents/Hassan/coding_projects/enterprise-knowledge-bot/knowledge-bot/.env.production
ExecStart=/home/hassan/Documents/Hassan/coding_projects/enterprise-knowledge-bot/knowledge-bot/venv/bin/uvicorn api.main:app --host 127.0.0.1 --port 8000
Restart=always
RestartSec=5s
TimeoutStopSec=10

[Install]
WantedBy=default.target
UNIT

echo "Configuring Celery Worker service..."
cat << 'UNIT' > "$SERVICE_DIR/knowledge-bot-worker.service"
[Unit]
Description=Enterprise Knowledge Bot Celery Background Worker
After=network.target knowledge-bot-backend.service

[Service]
Type=simple
WorkingDirectory=/home/hassan/Documents/Hassan/coding_projects/enterprise-knowledge-bot/knowledge-bot
EnvironmentFile=/home/hassan/Documents/Hassan/coding_projects/enterprise-knowledge-bot/knowledge-bot/.env.production
ExecStart=/home/hassan/Documents/Hassan/coding_projects/enterprise-knowledge-bot/knowledge-bot/venv/bin/celery -A src.worker.celery_app worker --loglevel=info
Restart=always
RestartSec=5s
TimeoutStopSec=10

[Install]
WantedBy=default.target
UNIT

echo "Configuring Frontend service..."
cat << 'UNIT' > "$SERVICE_DIR/knowledge-bot-frontend.service"
[Unit]
Description=Enterprise Knowledge Bot Next.js Frontend
After=network.target knowledge-bot-backend.service

[Service]
Type=simple
WorkingDirectory=/home/hassan/Documents/Hassan/coding_projects/enterprise-knowledge-bot/frontend
Environment="NODE_ENV=production"
Environment="PORT=3000"
Environment="HOSTNAME=127.0.0.1"
Environment="PATH=/home/hassan/.local/bin:/usr/local/bin:/usr/bin:/bin"
ExecStart=/home/hassan/.local/bin/node .next/standalone/server.js
Restart=always
RestartSec=5s
TimeoutStopSec=10

[Install]
WantedBy=default.target
UNIT

systemctl --user daemon-reload
echo "All 5 user services installed and systemd reloaded successfully."
