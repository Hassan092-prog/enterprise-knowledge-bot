"""
onnx_models.py — Local embedding and reranking models on ONNX Runtime (no PyTorch).

Drop-in replacements for the two sentence-transformers classes the app used:
  * OnnxSentenceEmbedder.encode(text | [texts])  ~ SentenceTransformer.encode
  * OnnxCrossEncoder.predict([[query, passage], ...]) ~ CrossEncoder.predict

Both load the official ONNX export (onnx/model.onnx) from the same pinned
HuggingFace snapshot the image bakes in, with the model's own tokenizer.json,
so vectors and scores match the PyTorch versions (verified: cosine 1.0 against
the stored Chroma vectors, identical reranker logits).
"""
import json
import os
from pathlib import Path
from typing import List, Sequence, Union

import numpy as np
import onnxruntime as ort
from huggingface_hub import snapshot_download
from tokenizers import Tokenizer

# Smaller batches give the same scores with much less memory
_BATCH_SIZE = int(os.getenv("ONNX_BATCH_SIZE", "32"))


def _resolve_repo(name: str) -> str:
    # sentence-transformers convention: a bare model name lives under that org.
    return name if "/" in name else f"sentence-transformers/{name}"


def _snapshot(name: str) -> Path:
    # Offline-friendly: with HF_HUB_OFFLINE=1 this resolves refs/main in the
    # local cache (pinned at build time) and never touches the network.
    return Path(snapshot_download(repo_id=_resolve_repo(name),
                                  allow_patterns=["*.json", "*.txt", "onnx/model.onnx"]))


def _session(model_dir: Path) -> ort.InferenceSession:
    opts = ort.SessionOptions()
    opts.intra_op_num_threads = int(os.getenv("ORT_INTRA_OP_THREADS", "2"))
    opts.inter_op_num_threads = 1
    return ort.InferenceSession(str(model_dir / "onnx" / "model.onnx"),
                                sess_options=opts, providers=["CPUExecutionProvider"])


def _tokenizer(model_dir: Path, max_length: int) -> Tokenizer:
    tok = Tokenizer.from_file(str(model_dir / "tokenizer.json"))
    tok.enable_truncation(max_length=max_length, strategy="longest_first")
    pad_id = tok.token_to_id("[PAD]")
    tok.enable_padding(pad_id=0 if pad_id is None else pad_id, pad_token="[PAD]")
    return tok


def _feeds(session: ort.InferenceSession, encodings) -> dict:
    cols = {
        "input_ids": [e.ids for e in encodings],
        "attention_mask": [e.attention_mask for e in encodings],
        "token_type_ids": [e.type_ids for e in encodings],
    }
    wanted = {i.name for i in session.get_inputs()}
    return {k: np.asarray(v, dtype=np.int64) for k, v in cols.items() if k in wanted}


class OnnxSentenceEmbedder:
    """Mean-pooled (and, if the model says so, L2-normalised) sentence embeddings."""

    def __init__(self, model_name: str):
        d = _snapshot(model_name)
        cfg_path = d / "sentence_bert_config.json"
        max_len = json.loads(cfg_path.read_text()).get("max_seq_length", 256) if cfg_path.exists() else 256
        modules_path = d / "modules.json"
        modules = json.loads(modules_path.read_text()) if modules_path.exists() else []
        self._normalize = any(m.get("type", "").endswith("Normalize") for m in modules)
        self._tok = _tokenizer(d, max_len)
        self._sess = _session(d)

    def encode(self, sentences: Union[str, Sequence[str]]) -> np.ndarray:
        single = isinstance(sentences, str)
        texts: List[str] = [sentences] if single else list(sentences)
        out = []
        for i in range(0, len(texts), _BATCH_SIZE):
            enc = self._tok.encode_batch(texts[i:i + _BATCH_SIZE])
            feeds = _feeds(self._sess, enc)
            hidden = self._sess.run(None, feeds)[0]                      # (batch, seq, dim)
            mask = feeds["attention_mask"][..., None].astype(np.float32)
            vec = (hidden * mask).sum(1) / np.clip(mask.sum(1), 1e-9, None)
            if self._normalize:
                vec = vec / np.clip(np.linalg.norm(vec, axis=1, keepdims=True), 1e-12, None)
            out.append(vec.astype(np.float32))
        arr = np.concatenate(out) if out else np.zeros((0, 0), dtype=np.float32)
        return arr[0] if single else arr


class OnnxCrossEncoder:
    """Raw relevance logits for (query, passage) pairs, like CrossEncoder.predict."""

    def __init__(self, model_name: str, max_length: int = 512):
        d = _snapshot(model_name)
        self._tok = _tokenizer(d, max_length)
        self._sess = _session(d)

    def predict(self, pairs: Sequence[Sequence[str]]) -> np.ndarray:
        scores = []
        for i in range(0, len(pairs), _BATCH_SIZE):
            batch = [(str(q), str(p)) for q, p in pairs[i:i + _BATCH_SIZE]]
            enc = self._tok.encode_batch(batch)
            logits = self._sess.run(None, _feeds(self._sess, enc))[0]    # (batch, 1)
            scores.append(np.asarray(logits, dtype=np.float32).reshape(len(batch), -1)[:, 0])
        return np.concatenate(scores) if scores else np.zeros(0, dtype=np.float32)
