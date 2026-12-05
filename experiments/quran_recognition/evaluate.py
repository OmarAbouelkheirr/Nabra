"""Comprehensive evaluation & benchmark comparing quran-asr-small vs quran-asr-tiny.

Evaluates:
1. Exact Ayah-level ground-truth clips (EveryAyah): single ayah, multi-ayah, partial mid-ayah,
   Basmala+ayah, repeated/ambiguous ayahs, Murattal & Mujawwad reciters.
2. Local Nabra test-split reciter recordings (Surah-level accuracy across known & unknown reciters).
3. Negative / non-Quran audio (Adhan, silence, white noise, modulated tones, very short clips).
4. Latency (ASR + matching) and peak memory.
"""
from __future__ import annotations

import csv
import json
import os
import sys
import time
import tracemalloc
import urllib.request
from pathlib import Path

import numpy as np

from matcher import QuranMatcher, levenshtein
from normalize import normalize_strict
from transcribe import DEFAULT_DATASET, QuranAsrRecognizer, load_audio_16k

BASE_DIR = Path(__file__).resolve().parent
EVAL_AUDIO_DIR = BASE_DIR / "eval_audio"
REPORTS_DIR = BASE_DIR / "reports"

# Public EveryAyah reciters (Murattal + Mujawwad + diverse styles)
EVERYAYAH_BASE = "https://everyayah.com/data"

# (reciter_folder, surah, ayah, category)
SINGLE_AYAH_SPECS: list[tuple[str, int, int, str]] = [
    ("Husary_128kbps", 1, 2, "murattal_short"),
    ("Husary_128kbps", 2, 255, "murattal_long"),
    ("Husary_128kbps", 18, 10, "murattal_medium"),
    ("Husary_128kbps", 36, 58, "murattal_short"),
    ("Husary_128kbps", 67, 2, "murattal_long"),
    ("Minshawy_Mujawwad_192kbps", 19, 4, "mujawwad_medium"),
    ("Minshawy_Mujawwad_192kbps", 93, 3, "mujawwad_short"),
    ("Minshawy_Mujawwad_192kbps", 112, 1, "mujawwad_short"),
    ("Alafasy_128kbps", 2, 286, "murattal_long"),
    ("Alafasy_128kbps", 59, 22, "murattal_long"),
    ("Alafasy_128kbps", 103, 2, "murattal_short"),
    ("Abdurrahmaan_As-Sudais_192kbps", 3, 185, "unseen_reciter"),
    ("Abdurrahmaan_As-Sudais_192kbps", 24, 35, "unseen_reciter"),
    ("Abdurrahmaan_As-Sudais_192kbps", 114, 4, "unseen_reciter"),
    ("Saood_ash-Shuraym_128kbps", 56, 1, "unseen_reciter"),
    ("Saood_ash-Shuraym_128kbps", 87, 1, "unseen_reciter"),
]

# (reciter_folder, surah, start_ayah, end_ayah, category)
MULTI_AYAH_SPECS: list[tuple[str, int, int, int, str]] = [
    ("Husary_128kbps", 1, 2, 4, "multi_fatihah"),
    ("Husary_128kbps", 112, 1, 4, "multi_ikhlas"),
    ("Alafasy_128kbps", 108, 1, 3, "multi_kawthar"),
    ("Alafasy_128kbps", 67, 1, 2, "multi_mulk"),
    ("Minshawy_Mujawwad_192kbps", 94, 1, 4, "multi_mujawwad"),
    ("Abdurrahmaan_As-Sudais_192kbps", 113, 1, 5, "multi_unseen"),
]

# Ambiguous repeated ayahs
AMBIGUOUS_SPECS: list[tuple[str, int, int, str]] = [
    ("Husary_128kbps", 55, 13, "repeated_rahman"),
    ("Alafasy_128kbps", 55, 16, "repeated_rahman"),
]


def download_ayah(reciter: str, surah: int, ayah: int) -> Path:
    fname = f"{surah:03d}{ayah:03d}.mp3"
    dest = EVAL_AUDIO_DIR / reciter / fname
    dest.parent.mkdir(parents=True, exist_ok=True)
    if dest.exists() and dest.stat().st_size > 1000:
        return dest
    url = f"{EVERYAYAH_BASE}/{reciter}/{fname}"
    req = urllib.request.Request(url, headers={"User-Agent": "Nabra-Eval/1.0"})
    with urllib.request.urlopen(req, timeout=30) as r:
        dest.write_bytes(r.read())
    return dest


def build_eval_samples(matcher: QuranMatcher) -> dict[str, list[dict]]:
    samples: dict[str, list[dict]] = {
        "single_ayah": [],
        "multi_ayah": [],
        "partial_ayah": [],
        "basmala_prefix": [],
        "ambiguous": [],
        "local_surah": [],
        "negative": [],
    }

    print("Preparing EveryAyah single-ayah clips...")
    for reciter, s, a, cat in SINGLE_AYAH_SPECS:
        try:
            path = download_ayah(reciter, s, a)
            wave = load_audio_16k(path)
            ref_text = normalize_strict(matcher.ayah_texts[(s, a)])
            samples["single_ayah"].append({
                "id": f"{reciter}_{s}:{a}",
                "wave": wave,
                "surah": s,
                "start_ayah": a,
                "end_ayah": a,
                "ref_norm": ref_text,
                "category": cat,
            })
        except Exception as e:
            print(f"  [skip] {reciter} {s}:{a}: {e}")

    print("Preparing EveryAyah multi-ayah clips...")
    for reciter, s, a0, a1, cat in MULTI_AYAH_SPECS:
        try:
            parts = [load_audio_16k(download_ayah(reciter, s, a)) for a in range(a0, a1 + 1)]
            wave = np.concatenate(parts)
            ref_text = normalize_strict(" ".join(matcher.ayah_texts[(s, a)] for a in range(a0, a1 + 1)))
            samples["multi_ayah"].append({
                "id": f"{reciter}_{s}:{a0}-{a1}",
                "wave": wave,
                "surah": s,
                "start_ayah": a0,
                "end_ayah": a1,
                "ref_norm": ref_text,
                "category": cat,
            })
        except Exception as e:
            print(f"  [skip] {reciter} {s}:{a0}-{a1}: {e}")

    print("Preparing partial mid-ayah clips (cropped 10s middle of long ayahs)...")
    for reciter, s, a in [("Husary_128kbps", 2, 255), ("Alafasy_128kbps", 2, 286), ("Abdurrahmaan_As-Sudais_192kbps", 24, 35)]:
        try:
            wave = load_audio_16k(download_ayah(reciter, s, a))
            dur = len(wave) / 16000.0
            if dur >= 14.0:
                mid_start = int((dur * 0.25) * 16000)
                crop = wave[mid_start : mid_start + 10 * 16000]
                samples["partial_ayah"].append({
                    "id": f"partial_{reciter}_{s}:{a}",
                    "wave": crop,
                    "surah": s,
                    "start_ayah": a,
                    "end_ayah": a,
                    "category": "partial_mid_ayah",
                })
        except Exception as e:
            print(f"  [skip partial] {reciter} {s}:{a}: {e}")

    print("Preparing Basmala + Surah 112:1-2 clip...")
    try:
        basm = load_audio_16k(download_ayah("Husary_128kbps", 1, 1))
        a1 = load_audio_16k(download_ayah("Husary_128kbps", 112, 1))
        a2 = load_audio_16k(download_ayah("Husary_128kbps", 112, 2))
        samples["basmala_prefix"].append({
            "id": "basmala_plus_112:1-2",
            "wave": np.concatenate([basm, a1, a2]),
            "surah": 112,
            "start_ayah": 1,
            "end_ayah": 2,
            "category": "basmala_prefix",
        })
    except Exception as e:
        print(f"  [skip basmala] {e}")

    print("Preparing ambiguous repeated ayah clips...")
    for reciter, s, a, cat in AMBIGUOUS_SPECS:
        try:
            wave = load_audio_16k(download_ayah(reciter, s, a))
            samples["ambiguous"].append({
                "id": f"{reciter}_{s}:{a}",
                "wave": wave,
                "surah": s,
                "start_ayah": a,
                "end_ayah": a,
                "category": cat,
            })
        except Exception as e:
            print(f"  [skip ambig] {e}")

    print("Preparing local Nabra test-split reciter clips (10s)...")
    manifest_path = BASE_DIR.parent.parent / "manifest.csv"
    if manifest_path.exists():
        with manifest_path.open("r", encoding="utf-8-sig") as f:
            rows = [r for r in csv.DictReader(f) if r.get("split") == "test" and r.get("surah_num", "").isdigit()]
        # Pick up to 16 diverse reciters/surahs
        seen_reciters: set[str] = set()
        for row in rows:
            rec_name = row["reciter_name"]
            if rec_name in seen_reciters:
                continue
            p = Path(row["file_path"])
            if not p.exists():
                continue
            try:
                wave = load_audio_16k(p, start_sec=25.0, duration_sec=10.0)
                if len(wave) >= 8 * 16000:
                    seen_reciters.add(rec_name)
                    samples["local_surah"].append({
                        "id": f"local_{rec_name}_s{row['surah_num']}",
                        "wave": wave,
                        "surah": int(row["surah_num"]),
                        "is_known_reciter": row.get("is_known") == "True",
                        "category": "local_10s",
                    })
            except Exception:
                continue
            if len(samples["local_surah"]) >= 16:
                break

    print("Preparing negative (non-Quran) test clips...")
    rng = np.random.default_rng(42)
    samples["negative"].append({"id": "silence_10s", "wave": np.zeros(160000, dtype=np.float32), "category": "silence"})
    samples["negative"].append({"id": "white_noise_10s", "wave": (rng.standard_normal(160000) * 0.05).astype(np.float32), "category": "noise"})
    t = np.arange(160000, dtype=np.float32) / 16000.0
    tone = (0.1 * np.sin(2 * np.pi * 440.0 * t) + 0.05 * np.sin(2 * np.pi * 880.0 * t)).astype(np.float32)
    samples["negative"].append({"id": "musical_tone_10s", "wave": tone, "category": "tone"})
    samples["negative"].append({"id": "very_short_0.5s", "wave": (rng.standard_normal(8000) * 0.02).astype(np.float32), "category": "short"})

    # Add real Adhan slices if present on disk
    adhan_path = Path(r"D:\صوتيات\القرآن الكريم\الطنطاوى\الاذان الطنطاوي .mp3")
    if adhan_path.exists():
        for idx, start in enumerate([5.0, 25.0, 50.0, 80.0]):
            try:
                w = load_audio_16k(adhan_path, start_sec=start, duration_sec=10.0)
                if len(w) >= 8 * 16000:
                    samples["negative"].append({"id": f"adhan_slice_{idx}", "wave": w, "category": "adhan"})
            except Exception:
                pass

    return samples


def compute_wer_cer(hyp: str, ref: str) -> tuple[float, float]:
    hw, rw = hyp.split(), ref.split()
    hc, rc = hyp.replace(" ", ""), ref.replace(" ", "")
    # word edit distance
    m, n = len(hw), len(rw)
    dp = list(range(n + 1))
    for i in range(1, m + 1):
        cur = [i] + [0] * n
        for j in range(1, n + 1):
            cur[j] = min(cur[j - 1] + 1, dp[j] + 1, dp[j - 1] + (0 if hw[i - 1] == rw[j - 1] else 1))
        dp = cur
    wer = dp[n] / max(1, n)
    cer = levenshtein(hc, rc) / max(1, len(rc))
    return wer, cer


def evaluate_model(model_key: str, matcher: QuranMatcher, samples: dict[str, list[dict]]) -> dict:
    model_dir = BASE_DIR / "models" / model_key
    model_size_mb = (model_dir / "model.int8.onnx").stat().st_size / (1024 * 1024)
    print(f"\n================ Evaluating {model_key} ({model_size_mb:.2f} MB) ================")

    tracemalloc.start()
    asr = QuranAsrRecognizer(model_dir, num_threads=2)

    asr_latencies: list[float] = []
    match_latencies: list[float] = []
    wers: list[float] = []
    cers: list[float] = []

    # 1. Single Ayah
    s_surah_ok = 0
    s_exact_ok = 0
    s_accepted = 0
    s_details = []
    for item in samples["single_ayah"]:
        text, asr_ms = asr.transcribe(item["wave"])
        res = matcher.match(text, audio_duration_sec=len(item["wave"]) / 16000.0)
        asr_latencies.append(asr_ms)
        match_latencies.append(res.matching_latency_ms)
        wer, cer = compute_wer_cer(normalize_strict(text), item["ref_norm"])
        wers.append(wer)
        cers.append(cer)
        accepted = res.status in ("recognized", "partial") and bool(res.passages)
        if accepted:
            s_accepted += 1
            p = res.passages[0]
            if p.surah_number == item["surah"]:
                s_surah_ok += 1
            if p.surah_number == item["surah"] and p.start_ayah == item["start_ayah"] and p.end_ayah == item["end_ayah"]:
                s_exact_ok += 1
        s_details.append({
            "id": item["id"],
            "status": res.status,
            "pred": f"{res.passages[0].surah_number}:{res.passages[0].start_ayah}-{res.passages[0].end_ayah}" if res.passages else None,
            "score": round(res.match_score, 3),
            "wer": round(wer, 3),
            "cer": round(cer, 3),
            "asr_ms": round(asr_ms, 1),
        })

    # 2. Multi Ayah
    m_surah_ok = 0
    m_exact_ok = 0
    m_details = []
    for item in samples["multi_ayah"]:
        text, asr_ms = asr.transcribe(item["wave"])
        res = matcher.match(text, audio_duration_sec=len(item["wave"]) / 16000.0)
        asr_latencies.append(asr_ms)
        match_latencies.append(res.matching_latency_ms)
        wer, cer = compute_wer_cer(normalize_strict(text), item["ref_norm"])
        wers.append(wer)
        cers.append(cer)
        if res.status in ("recognized", "partial") and res.passages:
            p = res.passages[0]
            if p.surah_number == item["surah"]:
                m_surah_ok += 1
            if p.surah_number == item["surah"] and p.start_ayah == item["start_ayah"] and p.end_ayah == item["end_ayah"]:
                m_exact_ok += 1
        m_details.append({
            "id": item["id"],
            "status": res.status,
            "pred": f"{res.passages[0].surah_number}:{res.passages[0].start_ayah}-{res.passages[0].end_ayah}" if res.passages else None,
            "score": round(res.match_score, 3),
        })

    # 3. Partial Mid-Ayah
    p_ok = 0
    p_details = []
    for item in samples["partial_ayah"]:
        text, asr_ms = asr.transcribe(item["wave"])
        res = matcher.match(text, audio_duration_sec=len(item["wave"]) / 16000.0)
        asr_latencies.append(asr_ms)
        match_latencies.append(res.matching_latency_ms)
        if res.status in ("recognized", "partial") and res.passages:
            p = res.passages[0]
            if p.surah_number == item["surah"] and p.start_ayah == item["start_ayah"]:
                p_ok += 1
        p_details.append({
            "id": item["id"],
            "status": res.status,
            "pred": f"{res.passages[0].surah_number}:{res.passages[0].start_ayah}-{res.passages[0].end_ayah}" if res.passages else None,
            "starts_mid": res.passages[0].starts_mid_ayah if res.passages else None,
            "ends_mid": res.passages[0].ends_mid_ayah if res.passages else None,
            "score": round(res.match_score, 3),
        })

    # 4. Basmala Prefix
    b_ok = 0
    for item in samples["basmala_prefix"]:
        text, asr_ms = asr.transcribe(item["wave"])
        res = matcher.match(text, audio_duration_sec=len(item["wave"]) / 16000.0)
        if res.status in ("recognized", "partial") and res.passages:
            p = res.passages[0]
            if p.surah_number == item["surah"] and p.start_ayah == item["start_ayah"] and p.end_ayah == item["end_ayah"]:
                b_ok += 1

    # 5. Ambiguous
    amb_detected = 0
    for item in samples["ambiguous"]:
        text, _ = asr.transcribe(item["wave"])
        res = matcher.match(text, audio_duration_sec=len(item["wave"]) / 16000.0)
        if res.status == "ambiguous":
            amb_detected += 1

    # 6. Local Nabra test-split reciters (10s clips)
    l_surah_ok = 0
    l_accepted = 0
    l_details = []
    for item in samples["local_surah"]:
        text, asr_ms = asr.transcribe(item["wave"])
        res = matcher.match(text, audio_duration_sec=len(item["wave"]) / 16000.0)
        asr_latencies.append(asr_ms)
        match_latencies.append(res.matching_latency_ms)
        if res.status in ("recognized", "partial") and res.passages:
            l_accepted += 1
            if res.passages[0].surah_number == item["surah"]:
                l_surah_ok += 1
        l_details.append({
            "id": item["id"],
            "expected_surah": item["surah"],
            "status": res.status,
            "pred": f"{res.passages[0].surah_number}:{res.passages[0].start_ayah}-{res.passages[0].end_ayah}" if res.passages else None,
            "score": round(res.match_score, 3),
        })

    # 7. Negative (Non-Quran)
    neg_false_accepts = 0
    neg_details = []
    for item in samples["negative"]:
        text, asr_ms = asr.transcribe(item["wave"])
        res = matcher.match(text, audio_duration_sec=len(item["wave"]) / 16000.0)
        if res.status in ("recognized", "partial"):
            neg_false_accepts += 1
        neg_details.append({
            "id": item["id"],
            "status": res.status,
            "raw_transcript": text[:60],
            "score": round(res.match_score, 3),
            "char_sim": round(res.char_similarity, 3),
        })

    _, peak_py_bytes = tracemalloc.get_traced_memory()
    tracemalloc.stop()

    n_single = max(1, len(samples["single_ayah"]))
    n_multi = max(1, len(samples["multi_ayah"]))
    n_partial = max(1, len(samples["partial_ayah"]))
    n_local = max(1, len(samples["local_surah"]))
    n_neg = max(1, len(samples["negative"]))
    n_amb = max(1, len(samples["ambiguous"]))

    summary = {
        "model": f"quran-asr-{model_key}-int8",
        "model_size_mb": round(model_size_mb, 2),
        "single_ayah_count": len(samples["single_ayah"]),
        "single_ayah_surah_acc": round(s_surah_ok / n_single * 100, 1),
        "single_ayah_exact_acc": round(s_exact_ok / n_single * 100, 1),
        "single_ayah_coverage": round(s_accepted / n_single * 100, 1),
        "multi_ayah_count": len(samples["multi_ayah"]),
        "multi_ayah_surah_acc": round(m_surah_ok / n_multi * 100, 1),
        "multi_ayah_exact_range_acc": round(m_exact_ok / n_multi * 100, 1),
        "partial_ayah_count": len(samples["partial_ayah"]),
        "partial_ayah_acc": round(p_ok / n_partial * 100, 1),
        "basmala_prefix_ok": b_ok,
        "ambiguous_detected": f"{amb_detected}/{len(samples['ambiguous'])}",
        "local_10s_count": len(samples["local_surah"]),
        "local_10s_surah_acc": round(l_surah_ok / n_local * 100, 1),
        "local_10s_coverage": round(l_accepted / n_local * 100, 1),
        "negative_count": len(samples["negative"]),
        "negative_false_accept_rate": round(neg_false_accepts / n_neg * 100, 1),
        "mean_wer_pct": round(float(np.mean(wers)) * 100, 2) if wers else None,
        "mean_cer_pct": round(float(np.mean(cers)) * 100, 2) if cers else None,
        "median_asr_latency_ms": round(float(np.median(asr_latencies)), 1) if asr_latencies else None,
        "mean_asr_latency_ms": round(float(np.mean(asr_latencies)), 1) if asr_latencies else None,
        "median_match_latency_ms": round(float(np.median(match_latencies)), 1) if match_latencies else None,
        "py_peak_mem_mb": round(peak_py_bytes / (1024 * 1024), 2),
        "details": {
            "single_ayah": s_details,
            "multi_ayah": m_details,
            "partial_ayah": p_details,
            "local_surah": l_details,
            "negative": neg_details,
        },
    }
    print(json.dumps({k: v for k, v in summary.items() if k != "details"}, ensure_ascii=False, indent=2))
    return summary


def main() -> None:
    if hasattr(sys.stdout, "reconfigure"):
        sys.stdout.reconfigure(encoding="utf-8")
    REPORTS_DIR.mkdir(parents=True, exist_ok=True)
    matcher = QuranMatcher(DEFAULT_DATASET)
    samples = build_eval_samples(matcher)

    results = {}
    for key in ["tiny", "small"]:
        results[key] = evaluate_model(key, matcher, samples)

    out_path = REPORTS_DIR / "model_comparison.json"
    out_path.write_text(json.dumps(results, ensure_ascii=False, indent=2), encoding="utf-8")
    print(f"\nSaved full comparison report to {out_path}")


if __name__ == "__main__":
    main()
