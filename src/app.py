from __future__ import annotations

import json
import time
from pathlib import Path
from typing import Any

import joblib
import numpy as np
from fastapi import FastAPI, File, Form, HTTPException, UploadFile
from fastapi.responses import FileResponse, JSONResponse
from fastapi.staticfiles import StaticFiles

from .audio import (
    decode_audio_bytes_ffmpeg,
    extract_features,
    prepare_inference_windows,
)
from .config import PROJECT_ROOT, load_config
from .train_eval import compute_knn_scores, compute_svm_ranking_scores

app = FastAPI(title="مين القارئ؟ — Quran Reciter Identification", version="1.0.0")

STATIC_DIR = PROJECT_ROOT / "static"
MODELS_DIR = PROJECT_ROOT / "models"

_STATE: dict[str, Any] = {}


def load_active_model() -> dict[str, Any]:
    if "bundle" in _STATE:
        return _STATE

    cfg = load_config()
    active_meta_path = MODELS_DIR / "active_model.json"
    if not active_meta_path.exists():
        raise RuntimeError(
            "Model not found. Run `python -m src.train_eval` first to train and save the models."
        )
    active_meta = json.loads(active_meta_path.read_text(encoding="utf-8"))
    model_path = MODELS_DIR / active_meta["active_model_file"]
    if not model_path.exists():
        raise RuntimeError(f"Active model file missing: {model_path}")

    bundle = joblib.load(model_path)
    _STATE["cfg"] = cfg
    _STATE["active_meta"] = active_meta
    _STATE["bundle"] = bundle
    return _STATE


def predict_from_audio_bytes(audio_bytes: bytes, filename: str = "audio.webm") -> dict[str, Any]:
    state = load_active_model()
    cfg = state["cfg"]
    bundle = state["bundle"]

    t0 = time.perf_counter()
    suffix = Path(filename).suffix or ".webm"
    sr = int(cfg["audio"]["sample_rate"])
    samples = decode_audio_bytes_ffmpeg(audio_bytes, suffix=suffix, sample_rate=sr)
    windows, clip_info = prepare_inference_windows(samples, cfg)
    window_feats = np.vstack([extract_features(w["samples"], cfg) for w in windows])
    weights = np.array([float(w.get("weight", 1.0)) for w in windows], dtype=np.float64)

    model_type = bundle["model_type"]
    pipeline = bundle["pipeline"]
    threshold = float(bundle["rejection_threshold"])
    window_mode = str(clip_info.get("window_mode", "single_window"))
    use_l2 = cfg.get("feature_backend", "speaker_embedding") == "speaker_embedding"

    top_candidates: list[dict[str, Any]] = []
    if model_type == "svm_rbf":
        if window_mode == "multi_window_long" and len(windows) > 1:
            # All windows are full 10s segments matching training; averaging OvR decision scores
            # gives highest closed-set accuracy and prevents false-positive acceptance on noisy segments.
            dec_mat = pipeline.decision_function(window_feats)
            dec = np.average(dec_mat, axis=0, weights=weights) if dec_mat.ndim > 1 else np.asarray([float(np.average(dec_mat, weights=weights))])
            classes = pipeline.named_steps["clf"].classes_
            best_idx = int(np.argmax(dec))
            raw_pred = str(classes[best_idx])
            score = float(dec[best_idx])
        else:
            # For 7.5–10s mic recordings (full clip + overlapping 6s sub-windows) or single clips,
            # weighted embedding fusion cancels transient noise before the RBF kernel.
            fused = np.average(window_feats, axis=0, weights=weights)
            if use_l2:
                fused = fused / (float(np.linalg.norm(fused)) + 1e-12)
            fused_2d = fused.reshape(1, -1)
            preds, scores = compute_svm_ranking_scores(pipeline, fused_2d)
            dec = pipeline.decision_function(fused_2d)[0]
            raw_pred = str(preds[0])
            score = float(scores[0])

        top3 = sorted(zip(bundle["classes"], dec), key=lambda kv: kv[1], reverse=True)[:3]
        top_candidates = [
            {"reciter_name": str(name), "ranking_score": round(float(val), 3)}
            for name, val in top3
        ]
        top3_str = " | ".join(f"{name}: {val:+.3f}" for name, val in top3)
        print(
            f"[PREDICT] file={filename} mode={window_mode} win={clip_info['window_count']} "
            f"dur={clip_info['original_duration_sec']}s rms={clip_info['rms']:.4f} "
            f"active={clip_info['active_ratio']:.2f} | top3: {top3_str} (thr={threshold:.3f})",
            flush=True,
        )
    else:
        fused = np.average(window_feats, axis=0, weights=weights)
        if use_l2:
            fused = fused / (float(np.linalg.norm(fused)) + 1e-12)
        preds, scores = compute_knn_scores(pipeline, fused.reshape(1, -1))
        raw_pred = str(preds[0])
        score = float(scores[0])

    is_known = bool(score >= threshold)
    display_name = raw_pred if is_known else cfg["unknown_label"]
    elapsed_ms = round((time.perf_counter() - t0) * 1000.0, 1)

    return {
        "reciter_name": display_name,
        "is_known": is_known,
        "ranking_score": round(score, 3),
        "threshold": round(threshold, 3),
        "top_candidates": top_candidates,
        "model_type": model_type,
        "elapsed_ms": elapsed_ms,
        "clip_info": clip_info,
    }


@app.on_event("startup")
def _startup() -> None:
    try:
        load_active_model()
    except Exception:
        # Allow server to start and surface a clear message on /api/health if models aren't trained yet
        pass


@app.get("/")
def index() -> FileResponse:
    return FileResponse(STATIC_DIR / "index.html")


@app.get("/api/health")
def health() -> JSONResponse:
    try:
        state = load_active_model()
        bundle = state["bundle"]
        return JSONResponse(
            {
                "status": "ok",
                "model_type": bundle["model_type"],
                "known_reciters": bundle["classes"],
                "rejection_threshold": round(float(bundle["rejection_threshold"]), 4),
                "segment_sec": float(bundle["segment_sec"]),
            }
        )
    except Exception as exc:
        return JSONResponse({"status": "error", "detail": str(exc)}, status_code=503)


@app.post("/api/predict")
async def predict(
    file: UploadFile = File(...),
    source: str = Form("upload"),
) -> JSONResponse:
    try:
        audio_bytes = await file.read()
        if not audio_bytes:
            raise HTTPException(status_code=400, detail="الملف الصوتي فارغ.")
        result = predict_from_audio_bytes(audio_bytes, filename=file.filename or "recording.webm")
        result["source"] = source
        return JSONResponse(result)
    except ValueError as exc:
        raise HTTPException(status_code=422, detail=str(exc)) from exc
    except HTTPException:
        raise
    except Exception as exc:
        raise HTTPException(status_code=500, detail=f"تعذّر تحليل الصوت: {exc}") from exc


if STATIC_DIR.exists():
    app.mount("/static", StaticFiles(directory=str(STATIC_DIR)), name="static")


def run_server() -> None:
    import uvicorn

    cfg = load_config()
    host = cfg["server"]["host"]
    port = int(cfg["server"]["port"])
    uvicorn.run("src.app:app", host=host, port=port, reload=False)


if __name__ == "__main__":
    run_server()
