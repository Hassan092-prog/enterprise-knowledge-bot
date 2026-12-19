"""Tests for the public portfolio demo app (api/demo.py). No network, no AI calls."""
import subprocess
import sys
from types import SimpleNamespace

import groq
import httpx
import pytest
from fastapi.testclient import TestClient
from langchain_core.documents import Document

from api import demo


class FakeRetriever:
    def __init__(self):
        self.calls = []

    def retrieve(self, query, **kwargs):
        self.calls.append((query, kwargs))
        return [
            Document(page_content="Report within 1 hour.", metadata={"source": "veltrix_security_policy.pdf", "page": 3, "chunk_id": "a"}),
            Document(page_content="Revenue was $48,500,000.", metadata={"source": "review.txt", "page": 1, "chunk_id": "b"}),
        ]


@pytest.fixture
def app_state(monkeypatch):
    """A demo app with a fake index and a fake model."""
    retriever, seen = FakeRetriever(), []

    def fake_stream(question, chunks, chat_history=None, llm=None, **_):
        seen.append((question, chat_history))
        yield "Within "
        yield "1 hour."

    monkeypatch.setattr(demo, "GROQ_API_KEY", "test")
    monkeypatch.setattr(demo, "build_index", lambda: (retriever, [{"file": "x", "title": "X", "text": "t"}]))
    monkeypatch.setattr(demo, "make_llm", lambda: None)
    monkeypatch.setattr(demo, "stream_answer", fake_stream)
    monkeypatch.setattr(demo, "_budget", demo.CallBudget(per_minute=3, per_day=5))
    monkeypatch.setattr(demo, "_cache", demo.OrderedDict())
    with TestClient(demo.app) as client:
        yield client, retriever, seen


def test_answer_shape_and_cached_repeat(app_state):
    client, retriever, seen = app_state
    first = client.post("/demo/ask", json={"question": "  How fast must I report?  "})
    assert first.status_code == 200
    body = first.json()
    assert (body["mode"], body["answer"]) == ("live", "Within 1 hour.")
    assert [(s["rank"], s["page"]) for s in body["sources"]] == [(1, 3), (2, None)]
    assert retriever.calls[0][1]["use_expansion"] is False

    again = client.post("/demo/ask", json={"question": "how fast  must i report?"}).json()
    assert again["mode"] == "cached"
    assert again["answered_at"] == body["answered_at"]
    assert len(seen) == 1


def test_followup_uses_fixed_server_side_context(app_state):
    client, retriever, seen = app_state
    assert client.post("/demo/ask", json={"preset": "followup"}).status_code == 200
    assert "Acme Corporation" in retriever.calls[0][0]
    assert "that total" in seen[0][0]
    assert len(seen[0][1]) == 2


@pytest.mark.parametrize("payload", [
    {}, {"question": ""}, {"question": "   a "}, {"question": "x" * 301}, {"preset": "nope"},
    {"question": "valid question", "preset": "incident"}, {"question": "valid question", "history": []},
])
def test_bad_input_is_refused_without_an_ai_call(app_state, payload):
    client, _, seen = app_state
    res = client.post("/demo/ask", json=payload)
    assert (res.status_code, res.json()["error"]["code"]) == (400, "BAD_REQUEST")
    assert seen == []


def test_minute_and_day_limits(app_state, monkeypatch):
    client, _, seen = app_state
    now = [1000.0]
    monkeypatch.setattr(demo, "time", SimpleNamespace(monotonic=lambda: now[0]))
    ask = lambda i: client.post("/demo/ask", json={"question": f"question {i}"})

    assert [ask(i).status_code for i in range(3)] == [200] * 3
    assert ask(3).json()["error"]["code"] == "BUSY"
    assert ask(0).json()["mode"] == "cached"      # repeats still work when busy
    now[0] += 61
    assert [ask(i).status_code for i in (4, 5)] == [200] * 2
    now[0] += 61
    assert ask(6).json()["error"]["code"] == "DAILY_LIMIT"
    now[0] += 86400
    assert ask(7).status_code == 200
    assert len(seen) == 6


def test_missing_key_is_a_clean_503(app_state, monkeypatch):
    client, _, seen = app_state
    monkeypatch.setattr(demo, "GROQ_API_KEY", "")
    assert client.post("/demo/ask", json={"preset": "incident"}).status_code == 503
    assert seen == []


def test_too_many_at_once_is_refused(app_state):
    client, _, seen = app_state
    assert demo._running.acquire(blocking=False) and demo._running.acquire(blocking=False)
    try:
        assert client.post("/demo/ask", json={"preset": "incident"}).json()["error"]["code"] == "BUSY"
    finally:
        demo._running.release()
        demo._running.release()
    assert seen == []
    assert client.post("/demo/ask", json={"preset": "incident"}).status_code == 200


def _rate_limited(*args, **kwargs):
    response = httpx.Response(429, request=httpx.Request("POST", "https://api.groq.com"))
    raise groq.RateLimitError("limit", response=response, body=None)
    yield


def _broken(*args, **kwargs):
    raise RuntimeError("secret visitor question")
    yield


@pytest.mark.parametrize("stream, status, code", [
    (_rate_limited, 429, "PROVIDER_LIMIT"),
    (_broken, 503, "UNAVAILABLE"),
    (lambda *a, **k: iter(["  "]), 503, "UNAVAILABLE"),
])
def test_model_failures_are_clean_and_not_cached(app_state, monkeypatch, caplog, stream, status, code):
    client, _, _ = app_state
    monkeypatch.setattr(demo, "stream_answer", stream)
    for _ in range(2):      # a second identical try proves the failure was not cached and the slot was freed
        res = client.post("/demo/ask", json={"preset": "incident"})
        assert (res.status_code, res.json()["error"]["code"]) == (status, code)
    assert "secret visitor question" not in res.text + caplog.text


def test_info_health_and_no_api_docs(app_state):
    client, _, seen = app_state
    assert client.get("/health").json() == {"status": "ok"}
    info = client.get("/demo/info").json()
    assert {p["id"] for p in info["presets"]} == set(demo.PRESETS)
    assert all(client.get(p).status_code == 404 for p in ("/docs", "/openapi.json", "/documents", "/auth/registration"))
    assert seen == []


def test_demo_never_loads_the_main_app_or_its_database():
    code = (
        "import sys, api.demo, src.retrieval.retriever; "
        "bad = {'api.main', 'api.auth', 'src.database', 'src.worker', 'src.storage'} & set(sys.modules); "
        "sys.exit(str(bad) if bad else 0)"
    )
    result = subprocess.run([sys.executable, "-c", code], capture_output=True, text=True)
    assert result.returncode == 0, result.stderr


def test_real_index_finds_the_right_passage(monkeypatch):
    """Uses the real documents and local models; the question buttons depend on this."""
    monkeypatch.setattr("src.config.EMBEDDING_MODEL", "all-MiniLM-L6-v2")
    monkeypatch.setenv("REDIS_URL", "redis://127.0.0.1:1/0")
    retriever, shown = demo.build_index()
    assert [d["file"] for d in shown] == [name for name, _ in demo.DOCUMENTS]
    assert all(len(d["text"]) > 1000 for d in shown)

    def passages(preset):
        p = demo.PRESETS[preset]
        return retriever.retrieve(p.get("search", p["question"]), k=demo.TOP_K, tenant_id=demo.TENANT_ID, use_expansion=False)

    top = passages("incident")[0]
    assert (top.metadata["source"], top.metadata["page"]) == ("veltrix_security_policy.pdf", 3)
    assert "within 1 hour of discovery" in top.page_content
    assert any("Parachute Lanyard" in d.page_content for d in passages("skates"))
    assert any("$48,500,000" in d.page_content for d in passages("revenue"))
    assert any("Roadrunner Guidance" in d.page_content for d in passages("followup"))
