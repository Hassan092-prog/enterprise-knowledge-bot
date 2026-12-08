# syntax=docker/dockerfile:1.7
# Backend API + Celery worker image (one image, two commands).

# ---------- builder: compile/install Python deps into a venv ----------
FROM python:3.12-slim AS builder
ENV PIP_DISABLE_PIP_VERSION_CHECK=1 PIP_NO_CACHE_DIR=1
RUN apt-get update \
 && apt-get install -y --no-install-recommends build-essential \
 && rm -rf /var/lib/apt/lists/*
RUN python -m venv /opt/venv
ENV PATH=/opt/venv/bin:$PATH

COPY requirements.txt /tmp/requirements.txt
# CPU-only torch first, so sentence-transformers never pulls the CUDA build.
RUN pip install torch==2.15.0 --index-url https://download.pytorch.org/whl/cpu \
 && pip install -r /tmp/requirements.txt
# Fail the build if any CUDA / triton package slipped in.
RUN if pip list --format=freeze | grep -iE '^(nvidia-|triton=)'; then echo "CUDA packages found" >&2; exit 1; fi \
 && python -c "import torch; assert not torch.cuda.is_available() and '+cpu' in torch.__version__, torch.__version__"

# Bake the HuggingFace models and tiktoken encodings into the image so the
# container can run with a read-only root filesystem and no model downloads.
# Models are pinned to exact commits. Repo ids are the names the app passes to
# CrossEncoder/SentenceTransformer (the cross-encoder repo was renamed upstream and
# redirects), and refs/main is pointed at the pinned commit so the app's
# unversioned, offline load resolves to exactly this snapshot.
ENV HF_HOME=/opt/models/hf TIKTOKEN_CACHE_DIR=/opt/models/tiktoken
RUN python - <<'PY'
import os
from pathlib import Path
from huggingface_hub import snapshot_download

PINS = {
    "cross-encoder/ms-marco-MiniLM-L-6-v2":   "233902d25c440f23af6f7d6e94d2946bac0bee0a",
    "sentence-transformers/all-MiniLM-L6-v2": "1110a243fdf4706b3f48f1d95db1a4f5529b4d41",
}
for repo, sha in PINS.items():
    snapshot_download(repo_id=repo, revision=sha,
                      allow_patterns=["*.json", "*.txt", "*.safetensors", "1_Pooling/*"])
    ref = Path(os.environ["HF_HOME"], "hub", "models--" + repo.replace("/", "--"), "refs", "main")
    ref.parent.mkdir(parents=True, exist_ok=True)
    ref.write_text(sha)
    print("pinned", repo, sha)
PY
# Prove the app's exact load calls work offline against the pinned snapshots.
RUN HF_HUB_OFFLINE=1 TRANSFORMERS_OFFLINE=1 python -c "from sentence_transformers import CrossEncoder, SentenceTransformer; \
CrossEncoder('cross-encoder/ms-marco-MiniLM-L-6-v2'); SentenceTransformer('all-MiniLM-L6-v2'); print('offline model load OK')" \
 && python -c "import tiktoken; [tiktoken.get_encoding(e) for e in ('cl100k_base','o200k_base')]"
# No package installer in the runtime venv (it is never needed there).
RUN pip uninstall -y pip

# ---------- runtime ----------
FROM python:3.12-slim AS runtime
RUN apt-get update \
 && apt-get install -y --no-install-recommends tesseract-ocr tesseract-ocr-eng poppler-utils libgomp1 \
 && rm -rf /var/lib/apt/lists/* \
 && groupadd --gid 1000 app \
 && useradd --uid 1000 --gid 1000 --no-create-home --home-dir /app --shell /usr/sbin/nologin app

COPY --from=builder /opt/venv /opt/venv
COPY --from=builder /opt/models /opt/models
ENV PATH=/opt/venv/bin:$PATH \
    PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    HF_HOME=/opt/models/hf \
    HF_HUB_OFFLINE=1 \
    TRANSFORMERS_OFFLINE=1 \
    TIKTOKEN_CACHE_DIR=/opt/models/tiktoken \
    MPLCONFIGDIR=/tmp/matplotlib \
    ANONYMIZED_TELEMETRY=False

WORKDIR /app
# Source is owned by root and read-only to the app user.
COPY . /app
# Writable mount points owned by the app user (a fresh named volume inherits this).
RUN mkdir -p /app/logs /app/data && chown 1000:1000 /app/logs /app/data
USER 1000:1000
EXPOSE 8000
CMD ["uvicorn", "api.main:app", "--host", "0.0.0.0", "--port", "8000"]
