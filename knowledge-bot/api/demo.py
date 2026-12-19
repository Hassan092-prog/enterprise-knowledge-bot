"""
demo.py — Public portfolio demo: questions about three fictional documents.

A separate app that runs in its own container ("demo" in docker-compose.yml).
It has no accounts, uploads or chat history, and is given no access to the
main app's PostgreSQL, Redis, ChromaDB or uploaded files. The documents are
indexed in memory each time it starts.

Question text is never logged (the container also runs with LOG_LEVEL=WARNING,
because the retrieval code logs queries at INFO).
"""
import logging
import os
import re
import threading
import time
from collections import OrderedDict, deque
from contextlib import asynccontextmanager
from datetime import datetime, timezone
from pathlib import Path
from typing import Literal, Optional

import groq
import numpy as np
from fastapi import FastAPI, Request
from fastapi.exceptions import RequestValidationError
from fastapi.responses import JSONResponse
from pydantic import BaseModel, ConfigDict, Field, model_validator

from src.config import GROQ_API_KEY, LLM_MODEL
from src.generation.llm_chain import extract_citation_metadata, stream_answer
from src.ingestion.chunker import chunk_documents
from src.ingestion.document_loader import load_document

logger = logging.getLogger("api.demo")

DOCS_DIR = Path(__file__).parent.parent / "demo_docs"
TENANT_ID = 1
TOP_K = 5
TIME_LIMIT_SECONDS = 20
MAX_ANSWER_TOKENS = 800          # includes the model's hidden reasoning tokens
MAX_PER_MINUTE = int(os.getenv("DEMO_MAX_PER_MINUTE", "2"))
MAX_PER_DAY = int(os.getenv("DEMO_MAX_PER_DAY", "35"))
CACHE_SIZE = 200

DOCUMENTS = [
    ("veltrix_security_policy.pdf", "Veltrix IT security policy"),
    ("Acme_Corporation_Q3_Financial_Review.txt", "Acme Q3 2026 financial review"),
    ("Acme_Proprietary_Product_Specs_and_Safety_Manual.txt", "Acme product safety manual"),
]

_REVENUE_QUESTION = "What was Acme Corporation's consolidated revenue in Q3 2026?"
PRESETS = {
    "incident": {"question": "How quickly must a security incident be reported?"},
    "skates": {"question": "What should I do if the rocket skates' steering fails?"},
    "revenue": {"question": _REVENUE_QUESTION},
    "followup": {
        "question": "Which division contributed the most to that total and what was its flagship product?",
        # Fixed context, so the follow-up needs no extra AI call and stores no visitor history.
        "search": "Which Acme Corporation division contributed the most to Q3 2026 revenue, and what was its flagship product?",
        "history": [
            {"role": "user", "content": _REVENUE_QUESTION},
            {"role": "assistant", "content": "Acme Corporation's consolidated revenue for Q3 2026 was $48,500,000 USD."},
        ],
    },
    "not_covered": {"question": "How many days of parental leave do employees get?"},
}


class DemoUnavailable(Exception):
    """The demo cannot answer now; the page should show a saved answer instead."""

    def __init__(self, status: int, code: str, message: str):
        self.status, self.code, self.message = status, code, message


class AskRequest(BaseModel):
    model_config = ConfigDict(extra="forbid", str_strip_whitespace=True)
    question: Optional[str] = Field(default=None, min_length=3, max_length=300)
    preset: Optional[Literal["incident", "skates", "revenue", "followup", "not_covered"]] = None

    @model_validator(mode="after")
    def exactly_one(self):
        if (self.question is None) == (self.preset is None):
            raise ValueError("Send either 'question' or 'preset', not both.")
        return self


class CallBudget:
    """Site-wide cap on AI calls (rolling minute and rolling 24 hours)."""

    def __init__(self, per_minute: int, per_day: int):
        self.per_minute, self.per_day = per_minute, per_day
        self._calls: deque = deque()
        self._lock = threading.Lock()

    def take(self) -> None:
        now = time.monotonic()
        with self._lock:
            while self._calls and now - self._calls[0] >= 86400:
                self._calls.popleft()
            if len(self._calls) >= self.per_day:
                raise DemoUnavailable(429, "DAILY_LIMIT", "The live demo has reached its daily limit.")
            if sum(now - t < 60 for t in self._calls) >= self.per_minute:
                raise DemoUnavailable(429, "BUSY", "The live demo is busy. Try again in a minute.")
            self._calls.append(now)


_budget = CallBudget(MAX_PER_MINUTE, MAX_PER_DAY)
_running = threading.BoundedSemaphore(2)
_cache: "OrderedDict[tuple, dict]" = OrderedDict()
_cache_lock = threading.Lock()
_retriever = None
_documents: list = []


class MemoryCollection:
    """The few ChromaDB collection calls VectorStore makes, over a handful of passages in memory.

    (The image ships ChromaDB's HTTP client only, so it has no local mode.)
    Metadata filters are ignored: every passage here is public demo text.
    """

    def __init__(self):
        self._ids, self._docs, self._metas, self._vectors = [], [], [], []

    def count(self):
        return len(self._ids)

    def add(self, ids, embeddings, documents, metadatas):
        self._ids += ids
        self._docs += documents
        self._metas += metadatas
        self._vectors += [np.asarray(v) / np.linalg.norm(v) for v in embeddings]

    def get(self, ids=None, where=None, include=()):
        keep = [i for i, x in enumerate(self._ids) if ids is None or x in ids]
        return {
            "ids": [self._ids[i] for i in keep],
            "documents": [self._docs[i] for i in keep],
            "metadatas": [dict(self._metas[i]) for i in keep],
        }

    def query(self, query_embeddings, n_results, where=None, include=()):
        q = np.asarray(query_embeddings[0])
        distances = 1 - np.stack(self._vectors) @ (q / np.linalg.norm(q))
        best = np.argsort(distances)[:n_results]
        return {
            "documents": [[self._docs[i] for i in best]],
            "metadatas": [[dict(self._metas[i]) for i in best]],
            "distances": [[float(distances[i]) for i in best]],
        }


def build_index():
    """Index the fixed documents in memory. No AI calls: summaries are skipped."""
    from src.config import EMBEDDING_MODEL
    from src.retrieval.onnx_models import OnnxCrossEncoder, OnnxSentenceEmbedder
    from src.retrieval.retriever import Retriever
    from src.retrieval.vector_store import VectorStore

    # Same search, merge and re-rank code as the main app; only the storage differs,
    # so the constructors (which connect to ChromaDB) are skipped.
    store = VectorStore.__new__(VectorStore)
    store._collection = MemoryCollection()
    store._mistral_client = store._embeddings = None
    store._local_embedder = OnnxSentenceEmbedder(EMBEDDING_MODEL)
    store._bm25_indices, store._bm25_versions = {}, {}
    retriever = Retriever.__new__(Retriever)
    retriever._store = store
    retriever._reranker = OnnxCrossEncoder("cross-encoder/ms-marco-MiniLM-L-6-v2")

    shown = []
    for filename, title in DOCUMENTS:
        pages = load_document(DOCS_DIR / filename)
        shown.append({"file": filename, "title": title, "text": "\n\n".join(p.page_content for p in pages)})
        store.add_documents(chunk_documents(pages), is_global=True, tenant_id=TENANT_ID)
    return retriever, shown


def make_llm():
    from langchain_groq import ChatGroq

    return ChatGroq(model=LLM_MODEL, temperature=0, max_tokens=MAX_ANSWER_TOKENS,
                    groq_api_key=GROQ_API_KEY, max_retries=0, timeout=TIME_LIMIT_SECONDS)


@asynccontextmanager
async def lifespan(app: FastAPI):
    global _retriever, _documents
    if not GROQ_API_KEY:
        logger.warning("GROQ_API_KEY is not set (.env.demo): questions will be answered with 503.")
    _retriever, _documents = build_index()
    yield


app = FastAPI(title="Knowledge Bot demo", lifespan=lifespan, docs_url=None, redoc_url=None, openapi_url=None)


@app.exception_handler(DemoUnavailable)
async def unavailable(request: Request, exc: DemoUnavailable):
    return JSONResponse(status_code=exc.status, content={"error": {"code": exc.code, "message": exc.message}})


@app.exception_handler(RequestValidationError)
async def invalid(request: Request, exc: RequestValidationError):
    message = "Send either a question of 3 to 300 characters or a known preset."
    return JSONResponse(status_code=400, content={"error": {"code": "BAD_REQUEST", "message": message}})


@app.get("/health")
def health():
    return {"status": "ok"}


@app.get("/demo/info")
def info():
    """Documents to show, and the suggested questions. Uses no AI call."""
    return {
        "model": LLM_MODEL,
        "documents": _documents,
        "presets": [{"id": key, "question": p["question"]} for key, p in PRESETS.items()],
    }


def _generate(question: str, search: str, history: Optional[list]) -> dict:
    started = time.monotonic()
    chunks = _retriever.retrieve(search, k=TOP_K, tenant_id=TENANT_ID, use_expansion=False)
    answer = ""
    for token in stream_answer(question, chunks, chat_history=history, llm=make_llm()):
        answer += token
        if time.monotonic() - started > TIME_LIMIT_SECONDS:
            raise TimeoutError
    if not answer.strip():
        raise ValueError("empty answer")
    return {
        "answer": answer.strip(),
        "sources": [
            {
                "rank": c["relevance_rank"],
                "source": c["source"],
                # Only PDFs have real page numbers
                "page": c["page"] if c["source"].lower().endswith(".pdf") else None,
                "excerpt": c["content"],
            }
            for c in extract_citation_metadata(chunks)
        ],
        "model": LLM_MODEL,
        "answered_at": datetime.now(timezone.utc).isoformat(timespec="seconds"),
        "latency_ms": int((time.monotonic() - started) * 1000),
    }


@app.post("/demo/ask")
def ask(body: AskRequest):
    """Answer one question. mode is 'live', or 'cached' for a repeat of an earlier live answer."""
    preset = PRESETS[body.preset] if body.preset else {"question": body.question}
    question = preset["question"]
    key = (body.preset if "history" in preset else None, re.sub(r"\s+", " ", question).lower())

    with _cache_lock:
        if key in _cache:
            _cache.move_to_end(key)
            return {"mode": "cached", **_cache[key]}

    if not GROQ_API_KEY:
        raise DemoUnavailable(503, "UNAVAILABLE", "The live demo is unavailable right now.")
    if not _running.acquire(blocking=False):
        raise DemoUnavailable(429, "BUSY", "The live demo is busy. Try again in a minute.")
    try:
        _budget.take()
        result = _generate(question, preset.get("search", question), preset.get("history"))
    except DemoUnavailable:
        raise
    except groq.RateLimitError:
        raise DemoUnavailable(429, "PROVIDER_LIMIT", "The AI service has reached its limit.") from None
    except Exception as exc:
        # The type only: exception text can contain the visitor's question
        logger.error("Demo answer failed: %s", type(exc).__name__)
        raise DemoUnavailable(503, "UNAVAILABLE", "The live demo is unavailable right now.") from None
    finally:
        _running.release()

    with _cache_lock:
        _cache[key] = result
        while len(_cache) > CACHE_SIZE:
            _cache.popitem(last=False)
    return {"mode": "live", **result}
