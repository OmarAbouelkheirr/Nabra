"""Standalone CLI for offline Quran Surah & Ayah recognition prototype.

Usage:
    python transcribe.py --audio sample.mp3 [--model small|tiny] [--start 0] [--duration 10]
"""
from __future__ import annotations

import argparse
import json
import subprocess
import sys
import tempfile
import time
from pathlib import Path

import numpy as np
import sherpa_onnx
import soundfile as sf
from scipy.signal import resample_poly

from matcher import QuranMatcher

BASE_DIR = Path(__file__).resolve().parent
DEFAULT_DATASET = BASE_DIR / "data" / "quran.json"


def load_audio_16k(path: Path, start_sec: float = 0.0, duration_sec: float | None = None) -> np.ndarray:
    """Load audio file (wav/flac/ogg/mp3/mp4/m4a) as 16 kHz mono float32."""
    try:
        wave, sr = sf.read(str(path), dtype="float32", always_2d=True)
        wave = wave.mean(axis=1)
        if sr != 16000:
            g = int(np.gcd(sr, 16000))
            wave = resample_poly(wave, 16000 // g, sr // g).astype(np.float32)
    except Exception:
        # Fallback to ffmpeg for mp3/mp4/m4a if libsndfile doesn't support codec
        with tempfile.NamedTemporaryFile(suffix=".wav", delete=False) as tmp:
            tmp_path = Path(tmp.name)
        try:
            cmd = ["ffmpeg", "-y", "-v", "error", "-i", str(path), "-ac", "1", "-ar", "16000", str(tmp_path)]
            subprocess.run(cmd, check=True)
            wave, _ = sf.read(str(tmp_path), dtype="float32", always_2d=False)
        finally:
            tmp_path.unlink(missing_ok=True)

    if start_sec > 0:
        s_idx = int(start_sec * 16000)
        wave = wave[s_idx:]
    if duration_sec is not None:
        wave = wave[: int(duration_sec * 16000)]
    return wave.astype(np.float32, copy=False)


class QuranAsrRecognizer:
    def __init__(self, model_dir: Path, num_threads: int = 2) -> None:
        self.model_dir = model_dir
        self.model_path = model_dir / "model.int8.onnx"
        self.tokens_path = model_dir / "tokens.txt"
        self.recognizer = sherpa_onnx.OfflineRecognizer.from_zipformer_ctc(
            model=str(self.model_path),
            tokens=str(self.tokens_path),
            num_threads=num_threads,
            provider="cpu",
        )

    def transcribe(self, samples_16k: np.ndarray) -> tuple[str, float]:
        t0 = time.perf_counter()
        stream = self.recognizer.create_stream()
        stream.accept_waveform(16000, samples_16k)
        self.recognizer.decode_stream(stream)
        text = stream.result.text.replace("▁", " ").strip()
        elapsed_ms = (time.perf_counter() - t0) * 1000.0
        return text, elapsed_ms


def main() -> None:
    if hasattr(sys.stdout, "reconfigure"):
        sys.stdout.reconfigure(encoding="utf-8")
    parser = argparse.ArgumentParser()
    parser.add_argument("--audio", required=True, help="Path to audio/video file")
    parser.add_argument("--model", choices=["small", "tiny"], default="small")
    parser.add_argument("--start", type=float, default=0.0)
    parser.add_argument("--duration", type=float, default=None)
    parser.add_argument("--threads", type=int, default=2)
    args = parser.parse_args()

    model_dir = BASE_DIR / "models" / args.model
    asr = QuranAsrRecognizer(model_dir, num_threads=args.threads)
    matcher = QuranMatcher(DEFAULT_DATASET)

    wave = load_audio_16k(Path(args.audio), start_sec=args.start, duration_sec=args.duration)
    transcript, asr_ms = asr.transcribe(wave)
    result = matcher.match(transcript, audio_duration_sec=len(wave) / 16000.0)

    payload: dict[str, object] = {
        "status": result.status,
        "model": f"quran-asr-{args.model}-int8",
        "audio_duration_sec": round(len(wave) / 16000.0, 2),
        "raw_transcript": transcript,
        "normalized_transcript": result.normalized_transcript,
        "match_score": round(result.match_score, 4),
        "char_similarity": round(result.char_similarity, 4),
        "matched_words": result.matched_words,
        "query_words": result.query_words,
        "asr_latency_ms": round(asr_ms, 1),
        "matching_latency_ms": round(result.matching_latency_ms, 1),
    }
    if result.passages:
        p = result.passages[0]
        payload["surah_number"] = p.surah_number
        payload["surah_name_ar"] = p.surah_name
        payload["start_ayah"] = p.start_ayah
        payload["end_ayah"] = p.end_ayah
        payload["starts_mid_ayah"] = p.starts_mid_ayah
        payload["ends_mid_ayah"] = p.ends_mid_ayah
        payload["canonical_text"] = " ".join(str(a["text"]) for a in p.canonical_ayahs)
    if result.alternatives:
        payload["alternatives"] = [
            {
                "surah_number": a.surah_number,
                "surah_name_ar": a.surah_name,
                "start_ayah": a.start_ayah,
                "end_ayah": a.end_ayah,
                "score": round(a.score, 4),
            }
            for a in result.alternatives
        ]
    print(json.dumps(payload, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
