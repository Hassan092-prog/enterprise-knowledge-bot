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
RUN pip install -r /tmp/requirements.txt
# The local models run on ONNX Runtime: fail the build if PyTorch or CUDA slipped in.
RUN if pip list --format=freeze | grep -iE '^(torch|nvidia-[a-z0-9-]+|triton)=='; then echo "PyTorch/CUDA packages found" >&2; exit 1; fi

# Bake the HuggingFace models and tiktoken encodings into the image so the
# container can run with a read-only root filesystem and no model downloads.
# Models are pinned to exact commits; only the tokenizer/config files and the
# official ONNX export (onnx/model.onnx) are fetched. Repo ids are the names the
# app passes to src/retrieval/onnx_models.py (the cross-encoder repo was renamed
# upstream and redirects), and refs/main is pointed at the pinned commit so the
# app's unversioned, offline load resolves to exactly this snapshot.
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
                      allow_patterns=["*.json", "*.txt", "onnx/model.onnx"])
    ref = Path(os.environ["HF_HOME"], "hub", "models--" + repo.replace("/", "--"), "refs", "main")
    ref.parent.mkdir(parents=True, exist_ok=True)
    ref.write_text(sha)
    print("pinned", repo, sha)
PY
RUN python -c "import tiktoken; [tiktoken.get_encoding(e) for e in ('cl100k_base','o200k_base')]"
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
    TIKTOKEN_CACHE_DIR=/opt/models/tiktoken \
    MPLCONFIGDIR=/tmp/matplotlib \
    ANONYMIZED_TELEMETRY=False

WORKDIR /app
# Source is owned by root and read-only to the app user.
COPY . /app
# Prove the app's own model loaders work offline against the baked snapshots.
RUN python -c "from src.retrieval.onnx_models import OnnxSentenceEmbedder, OnnxCrossEncoder; \
e = OnnxSentenceEmbedder('all-MiniLM-L6-v2').encode(['ok']); \
s = OnnxCrossEncoder('cross-encoder/ms-marco-MiniLM-L-6-v2').predict([('q', 'p')]); \
assert e.shape == (1, 384) and s.shape == (1,); print('offline ONNX model load OK')"
# Writable mount points owned by the app user (a fresh named volume inherits this).
RUN mkdir -p /app/logs /app/data && chown 1000:1000 /app/logs /app/data
USER 1000:1000
# Fail the build if any module the app imports is missing (e.g. a package that
# used to arrive only as a side dependency). Leaves no files behind in the image.
RUN python -c "import api.main, src.worker" && rm -rf /app/logs/* /app/data/*
EXPOSE 8000
CMD ["uvicorn", "api.main:app", "--host", "0.0.0.0", "--port", "8000"]
