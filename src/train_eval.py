from __future__ import annotations

import hashlib
import json
import os
import time
from concurrent.futures import ProcessPoolExecutor, ThreadPoolExecutor
from pathlib import Path
from typing import Any

import joblib
import numpy as np
import pandas as pd
from sklearn.metrics import accuracy_score, confusion_matrix, f1_score
from sklearn.model_selection import GroupKFold
from sklearn.multiclass import OneVsRestClassifier
from sklearn.neighbors import KNeighborsClassifier
from sklearn.pipeline import Pipeline
from sklearn.preprocessing import Normalizer, StandardScaler
from sklearn.svm import SVC

from .audio import (
    decode_audio_file_ffmpeg,
    extract_features,
    find_valid_segments,
    pick_spread_indices,
    simulate_live_hall_channel,
    simulate_mic_channel,
)
from .config import PROJECT_ROOT, load_config
from .manifest import build_manifest


def _parse_time_block(note: Any) -> tuple[float | None, float | None]:
    if not isinstance(note, str) or not note.startswith("single_file_block:"):
        return None, None
    span = note.split(":", 1)[1]
    parts = span.split("-")
    if len(parts) != 2:
        return None, None
    return float(parts[0]), float(parts[1])


def _decode_and_scan_file(args: tuple[str, str, int, float, float, float, float, float | None, float | None]) -> tuple[str, list[dict[str, Any]]]:
    row_key, fpath, sr, segment_sec, min_rms, min_active_ratio, active_frame_rms, t_start, t_end = args
    samples = decode_audio_file_ffmpeg(fpath, sample_rate=sr)
    offset_samples = 0
    if t_start is not None and t_end is not None:
        s0 = int(round(t_start * sr))
        s1 = min(samples.size, int(round(t_end * sr)))
        samples = samples[s0:s1]
        offset_samples = s0
    valid = find_valid_segments(
        samples=samples,
        sample_rate=sr,
        segment_sec=segment_sec,
        min_rms=min_rms,
        min_active_ratio=min_active_ratio,
        active_frame_rms=active_frame_rms,
    )
    if offset_samples > 0:
        for seg in valid:
            seg["start_sample"] += offset_samples
            seg["end_sample"] += offset_samples
            seg["start_sec"] = round(seg["start_sample"] / sr, 3)
    return row_key, valid


def _cache_key_for_file(
    fpath: str,
    segment_sec: float,
    target_n: int,
    cfg: dict[str, Any],
    seed: int,
    note: str = "",
) -> str:
    p = Path(fpath)
    stat = p.stat()
    backend = str(cfg.get("feature_backend", "speaker_embedding"))
    enc = str(cfg.get("speaker_encoder_model", "")) if backend == "speaker_embedding" else str(cfg.get("mfcc", {}))
    block_suffix = f"|{note}" if isinstance(note, str) and note.startswith("single_file_block:") else ""
    raw = f"{fpath}|{stat.st_size}|{int(stat.st_mtime)}|{segment_sec}|{target_n}|{backend}|{enc}|{seed}{block_suffix}"
    return hashlib.sha1(raw.encode("utf-8")).hexdigest()


def _extract_file_worker(
    args: tuple[dict[str, Any], list[dict[str, Any]], dict[str, Any], float, int, str]
) -> tuple[list[dict[str, Any]], list[np.ndarray]]:
    row_dict, chosen_segs, cfg, segment_sec, seed, cache_file_str = args
    cache_path = Path(cache_file_str)
    if cache_path.exists():
        data = np.load(cache_path, allow_pickle=True)
        rows_out = json.loads(str(data["rows_json"].item()))
        for r in rows_out:
            r["role"] = row_dict["role"]
            r["is_known"] = bool(row_dict["is_known"])
            r["split"] = row_dict["split"]
        feats_arr = data["features"]
        return rows_out, [feats_arr[i] for i in range(feats_arr.shape[0])]

    sr = int(cfg["audio"]["sample_rate"])
    fpath = str(row_dict["file_path"])
    samples = decode_audio_file_ffmpeg(fpath, sample_rate=sr)
    rng = np.random.default_rng(seed)

    rows_out: list[dict[str, Any]] = []
    feats_out: list[np.ndarray] = []
    for seg_idx, seg in enumerate(chosen_segs):
        clip = samples[seg["start_sample"] : seg["end_sample"]]
        base_meta = {
            "file_path": fpath,
            "reciter_name": row_dict["reciter_name"],
            "folder_name": row_dict["folder_name"],
            "role": row_dict["role"],
            "is_known": bool(row_dict["is_known"]),
            "surah_num": int(row_dict["surah_num"]),
            "split": row_dict["split"],
            "segment_index": seg_idx,
            "start_sec": seg["start_sec"],
            "duration_sec": segment_sec,
            "rms": seg["rms"],
            "active_ratio": seg["active_ratio"],
        }
        feats_out.append(extract_features(clip, cfg))
        rows_out.append({**base_meta, "channel": "clean"})

        mic_narrow = simulate_mic_channel(clip, sr, rng, variant=0)
        feats_out.append(extract_features(mic_narrow, cfg))
        rows_out.append({**base_meta, "channel": "mic_narrow"})

    if feats_out:
        cache_path.parent.mkdir(parents=True, exist_ok=True)
        np.savez_compressed(
            cache_path,
            features=np.vstack(feats_out),
            rows_json=np.array(json.dumps(rows_out, ensure_ascii=False)),
        )

    return rows_out, feats_out


def extract_balanced_dataset(
    manifest_df: pd.DataFrame,
    cfg: dict[str, Any],
    segment_sec: float,
    segments_csv_path: Path,
) -> tuple[pd.DataFrame, np.ndarray, float]:
    """
    Decode audio via FFmpeg in parallel across CPU cores, sample balanced non-silent segments
    per reciter within each surah, and extract speaker embeddings / MFCC features in parallel.
    Returns (segments_df, X_features, extraction_seconds).
    """
    t0 = time.perf_counter()
    audio_cfg = cfg["audio"]
    sr = int(audio_cfg["sample_rate"])
    min_rms = float(audio_cfg["min_rms"])
    min_active_ratio = float(audio_cfg["min_active_ratio"])
    active_frame_rms = float(audio_cfg["active_frame_rms"])
    max_per_surah = int(audio_cfg["max_segments_per_surah_reciter"])

    cpu_count = os.cpu_count() or 4
    io_workers = min(cpu_count, 12)
    proc_workers = max(2, min(cpu_count // 2, 6))

    # Pass 1: parallel FFmpeg decode & silence scan (cached on disk by file stat + scan params)
    cache_dir = PROJECT_ROOT / "models" / "embedding_cache"
    cache_dir.mkdir(parents=True, exist_ok=True)
    scan_cache_path = cache_dir / "_scan_cache.json"
    scan_cache: dict[str, list[dict[str, Any]]] = {}
    if scan_cache_path.exists():
        try:
            scan_cache = json.loads(scan_cache_path.read_text(encoding="utf-8"))
        except Exception:
            scan_cache = {}

    scan_tasks = []
    row_keys: list[str] = []
    row_scan_keys: list[str] = []
    candidates_by_row: dict[str, list[dict[str, Any]]] = {}
    for idx, row in enumerate(manifest_df.itertuples(index=False)):
        note = str(row.duplicate_notes) if pd.notna(row.duplicate_notes) else ""
        t_start, t_end = _parse_time_block(note)
        rkey = f"{idx}::{row.file_path}::{note}"
        row_keys.append(rkey)
        p_stat = Path(str(row.file_path)).stat()
        skey = hashlib.sha1(
            f"{row.file_path}|{p_stat.st_size}|{int(p_stat.st_mtime)}|{sr}|{segment_sec}|{min_rms}|{min_active_ratio}|{active_frame_rms}|{t_start}|{t_end}".encode("utf-8")
        ).hexdigest()
        row_scan_keys.append(skey)
        if skey in scan_cache:
            candidates_by_row[rkey] = scan_cache[skey]
        else:
            scan_tasks.append(
                (rkey, str(row.file_path), sr, segment_sec, min_rms, min_active_ratio, active_frame_rms, t_start, t_end)
            )

    if scan_tasks:
        rkey_to_skey = dict(zip(row_keys, row_scan_keys))
        with ThreadPoolExecutor(max_workers=io_workers) as ex:
            for rkey, valid in ex.map(_decode_and_scan_file, scan_tasks):
                candidates_by_row[rkey] = valid
                scan_cache[rkey_to_skey[rkey]] = valid
        scan_cache_path.write_text(json.dumps(scan_cache), encoding="utf-8")

    # Determine balanced segment count per surah for full-surah reciters, AND adaptive
    # per-reciter segment budget for reciters with fewer recordings so every reciter gets
    # ~180-198 clean train segments (~360-396 embeddings with mic_narrow), ~24 val, ~22 test!
    surah_target_counts: dict[int, int] = {}
    manifest_with_key = manifest_df.copy()
    manifest_with_key["_row_key"] = row_keys
    for surah_num, grp in manifest_with_key.groupby("surah_num"):
        counts = [len(candidates_by_row[str(rk)]) for rk in grp["_row_key"]]
        min_avail = min(counts) if counts else 0
        surah_target_counts[int(surah_num)] = min(max_per_surah, min_avail)

    reciter_split_file_counts: dict[tuple[str, str], int] = (
        manifest_df.groupby(["reciter_name", "split"]).size().to_dict()
    )
    train_budget = len(cfg["splits"]["train"]) * max_per_surah  # e.g. 11 * 18 = 198 clean segments/reciter
    val_budget = 24
    test_budget = 22

    # Pass 2: extract & cache per encoder (reuses existing CAM++ cache instantly when adding a 2nd encoder!)
    base_seed = int(cfg.get("random_seed", 42))
    backend = str(cfg.get("feature_backend", "speaker_embedding"))
    if backend == "speaker_embedding":
        raw_encoders = cfg.get("speaker_encoder_models")
        encoder_list = (
            [str(m) for m in raw_encoders]
            if isinstance(raw_encoders, list) and raw_encoders
            else [str(cfg.get("speaker_encoder_model", ""))]
        )
    else:
        encoder_list = ["mfcc"]

    per_encoder_mats: list[np.ndarray] = []
    segment_rows: list[dict[str, Any]] = []
    total_cached_hits = 0
    total_task_count = 0

    for enc_idx, enc_rel in enumerate(encoder_list):
        sub_cfg = (
            {**cfg, "speaker_encoder_model": enc_rel, "speaker_encoder_models": [enc_rel]}
            if backend == "speaker_embedding"
            else cfg
        )
        extract_tasks = []
        cached_hits = 0
        for idx, row in enumerate(manifest_df.itertuples(index=False)):
            fpath = str(row.file_path)
            note = str(row.duplicate_notes) if pd.notna(row.duplicate_notes) else ""
            surah_num = int(row.surah_num)
            valid = candidates_by_row[row_keys[idx]]
            n_files_in_split = int(reciter_split_file_counts.get((row.reciter_name, row.split), 1))

            if row.split == "train" and n_files_in_split < len(cfg["splits"]["train"]):
                desired = int(np.ceil(train_budget / max(n_files_in_split, 1)))
                target_n = min(len(valid), desired)
            elif row.split == "val" and n_files_in_split < len(cfg["splits"]["val"]):
                target_n = min(len(valid), val_budget)
            elif row.split == "test" and n_files_in_split < len(cfg["splits"]["test"]):
                target_n = min(len(valid), test_budget)
            else:
                target_n = surah_target_counts[surah_num]

            chosen_indices = pick_spread_indices(len(valid), target_n)
            chosen_segs = [valid[i] for i in chosen_indices]
            rec_hash = int(hashlib.sha1(str(row.reciter_name).encode("utf-8")).hexdigest()[:6], 16) % 1000
            file_seed = base_seed + surah_num * 100 + rec_hash
            ckey = _cache_key_for_file(fpath, segment_sec, target_n, sub_cfg, file_seed, note=note)
            cache_file = cache_dir / f"{ckey}.npz"
            if cache_file.exists():
                cached_hits += 1
            extract_tasks.append((row._asdict(), chosen_segs, sub_cfg, segment_sec, file_seed, str(cache_file)))

        total_cached_hits += cached_hits
        total_task_count += len(extract_tasks)
        enc_name = Path(enc_rel).name if backend == "speaker_embedding" else "mfcc"
        print(
            f"[Encoder {enc_idx + 1}/{len(encoder_list)}] {enc_name}: "
            f"cache hits {cached_hits}/{len(extract_tasks)}",
            flush=True,
        )

        enc_rows: list[dict[str, Any]] = []
        enc_feats: list[np.ndarray] = []
        if cached_hits == len(extract_tasks):
            for task in extract_tasks:
                rows_out, feats_out = _extract_file_worker(task)
                enc_rows.extend(rows_out)
                enc_feats.extend(feats_out)
        else:
            done_cnt = 0
            with ProcessPoolExecutor(max_workers=proc_workers) as pool:
                for rows_out, feats_out in pool.map(_extract_file_worker, extract_tasks):
                    enc_rows.extend(rows_out)
                    enc_feats.extend(feats_out)
                    done_cnt += 1
                    if done_cnt % 40 == 0 or done_cnt == len(extract_tasks):
                        print(f"  -> {enc_name}: {done_cnt}/{len(extract_tasks)} files done", flush=True)

        if enc_idx == 0:
            segment_rows = enc_rows
        mat = np.vstack(enc_feats)
        if backend == "speaker_embedding":
            mat = mat / (np.linalg.norm(mat, axis=1, keepdims=True) + 1e-12)
        per_encoder_mats.append(mat)

    if len(per_encoder_mats) == 1:
        X = per_encoder_mats[0]
    else:
        from .audio import get_speaker_encoder_weights

        enc_weights = get_speaker_encoder_weights(cfg, len(per_encoder_mats))
        weighted = [mat * np.sqrt(w) for mat, w in zip(per_encoder_mats, enc_weights)]
        X = np.hstack(weighted)
        X = X / (np.linalg.norm(X, axis=1, keepdims=True) + 1e-12)

    extraction_sec = time.perf_counter() - t0
    segments_df = pd.DataFrame(segment_rows)
    segments_df.to_csv(segments_csv_path, index=False, encoding="utf-8-sig")
    print(
        f"Prepared {len(segments_df)} segments ({X.shape[1]}-d) across {len(manifest_df)} files in {extraction_sec:.1f}s "
        f"(cache hits: {total_cached_hits}/{total_task_count})",
        flush=True,
    )
    return segments_df, X, round(extraction_sec, 3)


def _extract_live_hall_worker(
    args: tuple[str, list[dict[str, Any]], dict[str, Any], float, int, str]
) -> tuple[list[dict[str, Any]], list[np.ndarray]]:
    fpath, seg_metas, cfg, segment_sec, seed, cache_file_str = args
    cache_path = Path(cache_file_str)
    if cache_path.exists():
        data = np.load(cache_path, allow_pickle=True)
        rows_out = json.loads(str(data["rows_json"].item()))
        feats_arr = data["features"]
        return rows_out, [feats_arr[i] for i in range(feats_arr.shape[0])]

    sr = int(cfg["audio"]["sample_rate"])
    samples = decode_audio_file_ffmpeg(fpath, sample_rate=sr)
    rng = np.random.default_rng(seed)
    seg_len = int(round(segment_sec * sr))

    rows_out: list[dict[str, Any]] = []
    feats_out: list[np.ndarray] = []
    for idx_s, meta in enumerate(seg_metas):
        s0 = int(round(float(meta["start_sec"]) * sr))
        s1 = min(samples.size, s0 + seg_len)
        if s1 - s0 < int(6.0 * sr):
            continue
        clip = samples[s0:s1]
        # Alternate between 10s mosque/YouTube reverb and 6s reverberant mic sub-window
        crop_sec = 6.0 if (idx_s % 2 == 1) else None
        aug = simulate_live_hall_channel(clip, sr, rng, crop_sec=crop_sec)
        feats_out.append(extract_features(aug, cfg))
        rows_out.append(
            {
                "reciter_name": meta["reciter_name"],
                "surah_num": int(meta["surah_num"]),
                "channel": "live_hall_6s" if crop_sec is not None else "live_hall_10s",
            }
        )

    if feats_out:
        cache_path.parent.mkdir(parents=True, exist_ok=True)
        np.savez_compressed(
            cache_path,
            features=np.vstack(feats_out),
            rows_json=np.array(json.dumps(rows_out, ensure_ascii=False)),
        )
    return rows_out, feats_out


def extract_live_hall_train_augmentations(
    segments_df: pd.DataFrame,
    cfg: dict[str, Any],
    segment_sec: float,
    per_reciter_budget: int = 66,
) -> tuple[np.ndarray, np.ndarray, np.ndarray]:
    """
    Fast, cached live-hall / mosque reverb + 6s augmentation strictly on training segments.
    Preserves all existing clean/mic_narrow caches and adds ~66 reverberant clips per reciter.
    """
    t0 = time.perf_counter()
    clean_train = segments_df[
        (segments_df["split"] == "train")
        & (segments_df["is_known"])
        & (segments_df["channel"] == "clean")
    ]
    if clean_train.empty:
        return np.empty((0, 0)), np.empty((0,), dtype=object), np.empty((0,), dtype=int)

    # Pick ~per_reciter_budget evenly spread clean training segments per reciter
    picked_rows: list[dict[str, Any]] = []
    for _, grp in clean_train.groupby("reciter_name", sort=True):
        grp_sorted = grp.sort_values(["surah_num", "start_sec"])
        idxs = pick_spread_indices(len(grp_sorted), min(per_reciter_budget, len(grp_sorted)))
        for i in idxs:
            r = grp_sorted.iloc[i]
            picked_rows.append(
                {
                    "file_path": str(r["file_path"]),
                    "reciter_name": str(r["reciter_name"]),
                    "surah_num": int(r["surah_num"]),
                    "start_sec": float(r["start_sec"]),
                }
            )

    by_file: dict[str, list[dict[str, Any]]] = {}
    for item in picked_rows:
        by_file.setdefault(item["file_path"], []).append(item)

    cache_dir = PROJECT_ROOT / "models" / "embedding_cache"
    base_seed = int(cfg.get("random_seed", 42)) + 7777
    backend = str(cfg.get("feature_backend", "speaker_embedding"))
    raw_encoders = cfg.get("speaker_encoder_models")
    encoder_list = (
        [str(m) for m in raw_encoders]
        if backend == "speaker_embedding" and isinstance(raw_encoders, list) and raw_encoders
        else ([str(cfg.get("speaker_encoder_model", ""))] if backend == "speaker_embedding" else ["mfcc"])
    )

    cpu_count = os.cpu_count() or 4
    proc_workers = max(2, min(cpu_count // 2, 6))
    per_encoder_mats: list[np.ndarray] = []
    meta_rows: list[dict[str, Any]] = []
    file_items = sorted(by_file.items())

    for enc_idx, enc_rel in enumerate(encoder_list):
        sub_cfg = (
            {**cfg, "speaker_encoder_model": enc_rel, "speaker_encoder_models": [enc_rel]}
            if backend == "speaker_embedding"
            else cfg
        )
        tasks = []
        hits = 0
        for fpath, metas in file_items:
            p = Path(fpath)
            st = p.stat()
            sig_starts = ",".join(f"{m['start_sec']:.1f}" for m in metas)
            fseed = base_seed + int(hashlib.sha1(fpath.encode("utf-8")).hexdigest()[:6], 16) % 10000
            raw_key = f"live_hall_v1|{fpath}|{st.st_size}|{int(st.st_mtime)}|{segment_sec}|{enc_rel}|{sig_starts}|{fseed}"
            ckey = hashlib.sha1(raw_key.encode("utf-8")).hexdigest()
            cfile = cache_dir / f"live_{ckey}.npz"
            if cfile.exists():
                hits += 1
            tasks.append((fpath, metas, sub_cfg, segment_sec, fseed, str(cfile)))

        enc_name = Path(enc_rel).name if backend == "speaker_embedding" else "mfcc"
        print(f"[Live-Hall Aug {enc_idx + 1}/{len(encoder_list)}] {enc_name}: cache hits {hits}/{len(tasks)}", flush=True)

        enc_rows: list[dict[str, Any]] = []
        enc_feats: list[np.ndarray] = []
        if hits == len(tasks):
            for t in tasks:
                r_out, f_out = _extract_live_hall_worker(t)
                enc_rows.extend(r_out)
                enc_feats.extend(f_out)
        else:
            done = 0
            with ProcessPoolExecutor(max_workers=proc_workers) as pool:
                for r_out, f_out in pool.map(_extract_live_hall_worker, tasks):
                    enc_rows.extend(r_out)
                    enc_feats.extend(f_out)
                    done += 1
                    if done % 60 == 0 or done == len(tasks):
                        print(f"  -> live-hall {enc_name}: {done}/{len(tasks)} files done", flush=True)

        if enc_idx == 0:
            meta_rows = enc_rows
        mat = np.vstack(enc_feats)
        if backend == "speaker_embedding":
            mat = mat / (np.linalg.norm(mat, axis=1, keepdims=True) + 1e-12)
        per_encoder_mats.append(mat)

    if len(per_encoder_mats) == 1:
        X_aug = per_encoder_mats[0]
    else:
        from .audio import get_speaker_encoder_weights

        enc_weights = get_speaker_encoder_weights(cfg, len(per_encoder_mats))
        X_aug = np.hstack([m * np.sqrt(w) for m, w in zip(per_encoder_mats, enc_weights)])
        X_aug = X_aug / (np.linalg.norm(X_aug, axis=1, keepdims=True) + 1e-12)

    y_aug = np.array([r["reciter_name"] for r in meta_rows], dtype=object)
    g_aug = np.array([r["surah_num"] for r in meta_rows], dtype=int)
    print(f"Prepared {len(y_aug)} live-hall/6s train augmentations in {time.perf_counter() - t0:.1f}s", flush=True)
    return X_aug, y_aug, g_aug


def compute_svm_ranking_scores(model: Pipeline, X: np.ndarray) -> tuple[np.ndarray, np.ndarray]:
    """
    Compute raw SVM OvR decision_function scores for each sample.
    Returns (predicted_labels, top_score_per_sample).
    """
    if len(X) == 0:
        return np.empty((0,), dtype=object), np.empty((0,), dtype=np.float64)
    dec = model.decision_function(X)
    classes = model.named_steps["clf"].classes_
    if dec.ndim == 1:
        top_scores = np.abs(dec)
        preds = np.where(dec >= 0, classes[1], classes[0])
    else:
        best_idx = np.argmax(dec, axis=1)
        top_scores = dec[np.arange(dec.shape[0]), best_idx]
        preds = classes[best_idx]
    return preds, top_scores.astype(np.float64)


def compute_svm_impostor_scores(model: Pipeline, X: np.ndarray, y_true: np.ndarray) -> np.ndarray:
    """
    For each known validation sample, compute the highest OvR SVM score among all non-target classes
    (j != y_true). Used as an empirical impostor distribution for threshold tuning when all reciters
    are enrolled as known.
    """
    if len(X) == 0:
        return np.empty((0,), dtype=np.float64)
    dec = model.decision_function(X)
    classes = model.named_steps["clf"].classes_
    class_to_idx = {str(c): i for i, c in enumerate(classes)}
    masked = dec.copy()
    for row_i, lbl in enumerate(y_true):
        col = class_to_idx.get(str(lbl))
        if col is not None:
            masked[row_i, col] = -np.inf
    return np.max(masked, axis=1).astype(np.float64)


def compute_knn_scores(model: Pipeline, X: np.ndarray) -> tuple[np.ndarray, np.ndarray]:
    """
    For KNN, return predicted labels and negative mean distance to k neighbors
    (higher = closer to training manifold).
    """
    if len(X) == 0:
        return np.empty((0,), dtype=object), np.empty((0,), dtype=np.float64)
    scaler = model.named_steps["scaler"]
    clf: KNeighborsClassifier = model.named_steps["clf"]
    X_scaled = scaler.transform(X)
    dists, _ = clf.kneighbors(X_scaled)
    preds = clf.predict(X_scaled)
    # Higher score = closer to neighbors
    scores = -np.mean(dists, axis=1)
    return preds, scores.astype(np.float64)


def tune_rejection_threshold(
    known_scores: np.ndarray,
    known_correct_mask: np.ndarray,
    unknown_scores: np.ndarray,
) -> dict[str, Any]:
    """
    Select an unknown-reciter rejection threshold on validation data (known reciters + Al-Husary)
    maximizing balanced accuracy between known acceptance (correctly identified & accepted)
    and unknown rejection.
    """
    if len(unknown_scores) == 0:
        # Fallback when no separate unknown reciters exist: choose a conservative threshold
        # at the 10th percentile of correctly classified validation samples.
        valid_scores = known_scores[known_correct_mask]
        thr = float(np.percentile(valid_scores if len(valid_scores) > 0 else known_scores, 10))
        known_accept = known_scores >= thr
        known_correct_accept = np.logical_and(known_accept, known_correct_mask)
        return {
            "threshold": round(thr, 6),
            "val_known_accept_rate": round(float(np.mean(known_accept)), 4),
            "val_known_correct_accept_rate": round(float(np.mean(known_correct_accept)), 4),
            "val_known_false_reject_rate": round(1.0 - float(np.mean(known_accept)), 4),
            "val_unknown_reject_rate": None,
            "val_unknown_false_accept_rate": None,
            "val_balanced_score": round(float(np.mean(known_correct_accept)), 4),
        }

    all_scores = np.concatenate([known_scores, unknown_scores])
    uniq = np.unique(all_scores)
    # Candidate thresholds at midpoints between sorted unique scores
    candidates = np.concatenate(
        [
            [uniq[0] - 0.1],
            (uniq[:-1] + uniq[1:]) / 2.0,
            [uniq[-1] + 0.1],
        ]
    )

    best: dict[str, Any] | None = None
    for thr in candidates:
        known_accept = known_scores >= thr
        known_correct_accept = np.logical_and(known_accept, known_correct_mask)
        unknown_reject = unknown_scores < thr

        known_accept_rate = float(np.mean(known_accept))
        known_correct_accept_rate = float(np.mean(known_correct_accept))
        unknown_reject_rate = float(np.mean(unknown_reject))
        unknown_far = 1.0 - unknown_reject_rate

        # Balanced objective: equal weight to accepting known reciters accurately and rejecting unknown
        balanced_score = 0.5 * known_correct_accept_rate + 0.5 * unknown_reject_rate
        # Tie-breaker: prefer higher unknown rejection, then higher known acceptance
        key = (round(balanced_score, 6), round(unknown_reject_rate, 6), round(known_accept_rate, 6))

        if best is None or key > best["_key"]:
            best = {
                "_key": key,
                "threshold": round(float(thr), 6),
                "val_known_accept_rate": round(known_accept_rate, 4),
                "val_known_correct_accept_rate": round(known_correct_accept_rate, 4),
                "val_known_false_reject_rate": round(1.0 - known_accept_rate, 4),
                "val_unknown_reject_rate": round(unknown_reject_rate, 4),
                "val_unknown_false_accept_rate": round(unknown_far, 4),
                "val_balanced_score": round(balanced_score, 4),
            }

    assert best is not None
    best.pop("_key", None)
    return best


def evaluate_model_with_threshold(
    y_true_known: np.ndarray,
    preds_known: np.ndarray,
    scores_known: np.ndarray,
    preds_unknown: np.ndarray,
    scores_unknown: np.ndarray,
    classes: list[str],
    threshold: float,
) -> dict[str, Any]:
    # Closed-set metrics (without rejection)
    closed_acc = float(accuracy_score(y_true_known, preds_known))
    closed_macro_f1 = float(f1_score(y_true_known, preds_known, labels=classes, average="macro", zero_division=0))
    cm = confusion_matrix(y_true_known, preds_known, labels=classes)

    # Open-set metrics (with rejection threshold)
    known_accepted = scores_known >= threshold
    known_rejected = ~known_accepted
    known_correct_after_rej = np.logical_and(known_accepted, preds_known == y_true_known)
    known_wrong_after_rej = np.logical_and(known_accepted, preds_known != y_true_known)

    if len(scores_unknown) > 0:
        unknown_accepted = scores_unknown >= threshold
        unknown_rejected = ~unknown_accepted
        unknown_assigned_counts: dict[str, int] = {}
        for lbl in preds_unknown[unknown_accepted]:
            unknown_assigned_counts[str(lbl)] = unknown_assigned_counts.get(str(lbl), 0) + 1
        unk_block = {
            "n_segments": int(len(scores_unknown)),
            "correctly_rejected": int(np.sum(unknown_rejected)),
            "falsely_accepted": int(np.sum(unknown_accepted)),
            "rejection_rate": round(float(np.mean(unknown_rejected)), 4),
            "false_accept_rate": round(float(np.mean(unknown_accepted)), 4),
            "falsely_assigned_to": unknown_assigned_counts,
        }
    else:
        unk_block = {
            "n_segments": 0,
            "correctly_rejected": 0,
            "falsely_accepted": 0,
            "rejection_rate": None,
            "false_accept_rate": None,
            "falsely_assigned_to": {},
        }

    return {
        "closed_set": {
            "n_segments": int(len(y_true_known)),
            "accuracy": round(closed_acc, 4),
            "macro_f1": round(closed_macro_f1, 4),
            "confusion_matrix": {
                "labels": classes,
                "matrix": cm.tolist(),
            },
        },
        "open_set_known": {
            "n_segments": int(len(y_true_known)),
            "accepted_and_correct": int(np.sum(known_correct_after_rej)),
            "accepted_and_wrong": int(np.sum(known_wrong_after_rej)),
            "falsely_rejected": int(np.sum(known_rejected)),
            "correct_after_rejection_rate": round(float(np.mean(known_correct_after_rej)), 4),
            "false_reject_rate": round(float(np.mean(known_rejected)), 4),
        },
        "open_set_unknown": unk_block,
    }


def run_experiment(
    manifest_df: pd.DataFrame,
    cfg: dict[str, Any],
    segment_sec: float,
    segments_csv_path: Path,
    save_models: bool = False,
) -> dict[str, Any]:
    segments_df, X, extraction_sec = extract_balanced_dataset(
        manifest_df=manifest_df,
        cfg=cfg,
        segment_sec=segment_sec,
        segments_csv_path=segments_csv_path,
    )

    # Train uses clean + mic-augmented copies (all strictly from training surahs)
    train_mask = (segments_df["split"] == "train") & (segments_df["is_known"])
    # Val threshold tuning uses both clean and mic_narrow so threshold works for both uploads and live mic
    val_known_mask = (segments_df["split"] == "val") & (segments_df["is_known"])
    val_unk_mask = (segments_df["split"] == "val") & (~segments_df["is_known"])
    # Test is evaluated separately on clean studio clips AND simulated phone-mic clips
    test_known_mask = (segments_df["split"] == "test") & (segments_df["is_known"]) & (segments_df["channel"] == "clean")
    test_unk_mask = (segments_df["split"] == "test") & (~segments_df["is_known"]) & (segments_df["channel"] == "clean")
    test_mic_known_mask = (segments_df["split"] == "test") & (segments_df["is_known"]) & (segments_df["channel"] == "mic_narrow")
    test_mic_unk_mask = (segments_df["split"] == "test") & (~segments_df["is_known"]) & (segments_df["channel"] == "mic_narrow")

    X_train = X[train_mask]
    y_train = segments_df.loc[train_mask, "reciter_name"].to_numpy()
    g_train = segments_df.loc[train_mask, "surah_num"].to_numpy().copy()

    # Append live-hall / mosque reverb + 6s augmentations strictly to training data
    if segment_sec >= 9.0:
        X_live, y_live, g_live = extract_live_hall_train_augmentations(
            segments_df=segments_df,
            cfg=cfg,
            segment_sec=segment_sec,
            per_reciter_budget=66,
        )
        if len(y_live) > 0:
            X_train = np.vstack([X_train, X_live])
            y_train = np.concatenate([y_train, y_live])
            g_train = np.concatenate([g_train, g_live])

    # For reciters with fewer than 6 train surah groups (e.g., 1-5 long recordings),
    # divide their segments into 6 contiguous temporal blocks for internal CV only so every CV fold includes all reciters.
    for rec_name in np.unique(y_train):
        idx_arr = np.where(y_train == rec_name)[0]
        if len(np.unique(g_train[idx_arr])) < 6:
            train_surah_slots = sorted(cfg["splits"]["train"])[:6]
            blocks = np.array_split(idx_arr, len(train_surah_slots))
            for b_i, b_idx in enumerate(blocks):
                g_train[b_idx] = train_surah_slots[b_i]

    X_val_known = X[val_known_mask]
    y_val_known = segments_df.loc[val_known_mask, "reciter_name"].to_numpy()
    X_val_unk = X[val_unk_mask]

    X_test_known = X[test_known_mask]
    y_test_known = segments_df.loc[test_known_mask, "reciter_name"].to_numpy()
    X_test_unk = X[test_unk_mask]

    X_test_mic_known = X[test_mic_known_mask]
    y_test_mic_known = segments_df.loc[test_mic_known_mask, "reciter_name"].to_numpy()
    X_test_mic_unk = X[test_mic_unk_mask]

    classes = sorted(np.unique(y_train).tolist())
    n_groups = min(3 if len(classes) > 15 else 6, len(np.unique(g_train)))
    gkf = GroupKFold(n_splits=n_groups)

    # For unit-sphere neural speaker embeddings, L2 Normalizer preserves exact cosine geometry;
    # for raw MFCCs, StandardScaler normalizes feature scales from train only.
    use_l2 = cfg.get("feature_backend", "speaker_embedding") == "speaker_embedding"
    scaler_cls = (lambda: Normalizer(norm="l2")) if use_l2 else (lambda: StandardScaler())

    # 1. Tune SVM (RBF) inside train with GroupKFold by surah
    svm_grid = (
        [{"C": c, "gamma": 1.5} for c in [5.0, 10.0]]
        if use_l2
        else [{"C": c, "gamma": g} for c in [0.5, 1.0, 2.0, 5.0, 10.0] for g in ["scale", 0.002, 0.005, 0.01]]
    )
    svm_cv_results = []
    best_svm_params = None
    best_svm_cv_f1 = -1.0

    for params in svm_grid:
        fold_f1s = []
        for tr_idx, va_idx in gkf.split(X_train, y_train, g_train):
            pipe = Pipeline(
                [
                    ("scaler", scaler_cls()),
                    ("clf", OneVsRestClassifier(SVC(kernel="rbf", C=params["C"], gamma=params["gamma"]), n_jobs=-1)),
                ]
            )
            pipe.fit(X_train[tr_idx], y_train[tr_idx])
            pred = pipe.predict(X_train[va_idx])
            fold_f1s.append(f1_score(y_train[va_idx], pred, average="macro", zero_division=0))
        mean_f1 = float(np.mean(fold_f1s))
        svm_cv_results.append({**params, "cv_macro_f1": round(mean_f1, 4)})
        if mean_f1 > best_svm_cv_f1:
            best_svm_cv_f1 = mean_f1
            best_svm_params = params

    assert best_svm_params is not None
    t_svm_start = time.perf_counter()
    svm_pipe = Pipeline(
        [
            ("scaler", scaler_cls()),
            ("clf", OneVsRestClassifier(SVC(kernel="rbf", C=best_svm_params["C"], gamma=best_svm_params["gamma"]), n_jobs=-1)),
        ]
    )
    svm_pipe.fit(X_train, y_train)
    svm_train_sec = time.perf_counter() - t_svm_start

    # Single-segment prediction timing (average over 50 runs on one sample)
    sample_x = X_test_known[:1]
    t_pred_start = time.perf_counter()
    for _ in range(50):
        compute_svm_ranking_scores(svm_pipe, sample_x)
    svm_single_pred_ms = ((time.perf_counter() - t_pred_start) / 50.0) * 1000.0

    # Validation threshold selection for SVM (uses held-out unknown reciters if present,
    # otherwise uses non-target OvR impostor scores from validation known samples).
    svm_val_known_preds, svm_val_known_scores = compute_svm_ranking_scores(svm_pipe, X_val_known)
    svm_val_unk_preds, svm_val_unk_scores = compute_svm_ranking_scores(svm_pipe, X_val_unk)
    svm_val_thr_unk_scores = (
        svm_val_unk_scores
        if len(svm_val_unk_scores) > 0
        else compute_svm_impostor_scores(svm_pipe, X_val_known, y_val_known)
    )
    svm_thr_info = tune_rejection_threshold(
        known_scores=svm_val_known_scores,
        known_correct_mask=(svm_val_known_preds == y_val_known),
        unknown_scores=svm_val_thr_unk_scores,
    )
    svm_threshold = svm_thr_info["threshold"]

    # Validation & Final Test evaluation for SVM
    svm_val_eval = evaluate_model_with_threshold(
        y_true_known=y_val_known,
        preds_known=svm_val_known_preds,
        scores_known=svm_val_known_scores,
        preds_unknown=svm_val_unk_preds,
        scores_unknown=svm_val_unk_scores,
        classes=classes,
        threshold=svm_threshold,
    )
    svm_test_known_preds, svm_test_known_scores = compute_svm_ranking_scores(svm_pipe, X_test_known)
    svm_test_unk_preds, svm_test_unk_scores = compute_svm_ranking_scores(svm_pipe, X_test_unk)
    svm_test_eval = evaluate_model_with_threshold(
        y_true_known=y_test_known,
        preds_known=svm_test_known_preds,
        scores_known=svm_test_known_scores,
        preds_unknown=svm_test_unk_preds,
        scores_unknown=svm_test_unk_scores,
        classes=classes,
        threshold=svm_threshold,
    )
    svm_test_mic_known_preds, svm_test_mic_known_scores = compute_svm_ranking_scores(svm_pipe, X_test_mic_known)
    svm_test_mic_unk_preds, svm_test_mic_unk_scores = compute_svm_ranking_scores(svm_pipe, X_test_mic_unk)
    svm_test_mic_eval = evaluate_model_with_threshold(
        y_true_known=y_test_mic_known,
        preds_known=svm_test_mic_known_preds,
        scores_known=svm_test_mic_known_scores,
        preds_unknown=svm_test_mic_unk_preds,
        scores_unknown=svm_test_mic_unk_scores,
        classes=classes,
        threshold=svm_threshold,
    )

    # 2. Tune KNN inside train with GroupKFold by surah
    knn_grid = (
        [{"n_neighbors": k, "weights": "distance", "metric": "euclidean"} for k in [3, 5, 7]]
        if len(classes) > 15
        else [
            {"n_neighbors": k, "weights": w, "metric": m}
            for k in [3, 5, 7, 9, 11, 15]
            for w in ["uniform", "distance"]
            for m in ["euclidean", "manhattan"]
        ]
    )
    best_knn_params = None
    best_knn_cv_f1 = -1.0

    for params in knn_grid:
        fold_f1s = []
        for tr_idx, va_idx in gkf.split(X_train, y_train, g_train):
            pipe = Pipeline(
                [
                    ("scaler", scaler_cls()),
                    (
                        "clf",
                        KNeighborsClassifier(
                            n_neighbors=params["n_neighbors"],
                            weights=params["weights"],
                            metric=params["metric"],
                            n_jobs=-1,
                        ),
                    ),
                ]
            )
            pipe.fit(X_train[tr_idx], y_train[tr_idx])
            pred = pipe.predict(X_train[va_idx])
            fold_f1s.append(f1_score(y_train[va_idx], pred, average="macro", zero_division=0))
        mean_f1 = float(np.mean(fold_f1s))
        if mean_f1 > best_knn_cv_f1:
            best_knn_cv_f1 = mean_f1
            best_knn_params = params

    assert best_knn_params is not None
    t_knn_start = time.perf_counter()
    knn_pipe = Pipeline(
        [
            ("scaler", scaler_cls()),
            (
                "clf",
                KNeighborsClassifier(
                    n_neighbors=best_knn_params["n_neighbors"],
                    weights=best_knn_params["weights"],
                    metric=best_knn_params["metric"],
                    n_jobs=-1,
                ),
            ),
        ]
    )
    knn_pipe.fit(X_train, y_train)
    knn_train_sec = time.perf_counter() - t_knn_start

    t_pred_start = time.perf_counter()
    for _ in range(50):
        compute_knn_scores(knn_pipe, sample_x)
    knn_single_pred_ms = ((time.perf_counter() - t_pred_start) / 50.0) * 1000.0

    # Validation threshold selection for KNN (distance-based score) for fair comparison
    knn_val_known_preds, knn_val_known_scores = compute_knn_scores(knn_pipe, X_val_known)
    knn_val_unk_preds, knn_val_unk_scores = compute_knn_scores(knn_pipe, X_val_unk)
    knn_thr_info = tune_rejection_threshold(
        known_scores=knn_val_known_scores,
        known_correct_mask=(knn_val_known_preds == y_val_known),
        unknown_scores=knn_val_unk_scores,
    )
    knn_threshold = knn_thr_info["threshold"]

    knn_val_eval = evaluate_model_with_threshold(
        y_true_known=y_val_known,
        preds_known=knn_val_known_preds,
        scores_known=knn_val_known_scores,
        preds_unknown=knn_val_unk_preds,
        scores_unknown=knn_val_unk_scores,
        classes=classes,
        threshold=knn_threshold,
    )
    knn_test_known_preds, knn_test_known_scores = compute_knn_scores(knn_pipe, X_test_known)
    knn_test_unk_preds, knn_test_unk_scores = compute_knn_scores(knn_pipe, X_test_unk)
    knn_test_eval = evaluate_model_with_threshold(
        y_true_known=y_test_known,
        preds_known=knn_test_known_preds,
        scores_known=knn_test_known_scores,
        preds_unknown=knn_test_unk_preds,
        scores_unknown=knn_test_unk_scores,
        classes=classes,
        threshold=knn_threshold,
    )

    # Single-clip end-to-end feature extraction timing
    first_test_file = str(segments_df.loc[test_known_mask, "file_path"].iloc[0])
    sample_audio = decode_audio_file_ffmpeg(first_test_file, sample_rate=int(cfg["audio"]["sample_rate"]))
    seg_len = int(round(segment_sec * int(cfg["audio"]["sample_rate"])))
    t_feat_start = time.perf_counter()
    for _ in range(5):
        extract_features(sample_audio[:seg_len], cfg)
    single_mfcc_ms = ((time.perf_counter() - t_feat_start) / 5.0) * 1000.0

    # Save trained models for the primary (10s) experiment
    if save_models:
        models_dir = PROJECT_ROOT / "models"
        models_dir.mkdir(parents=True, exist_ok=True)
        svm_bundle = {
            "model_type": "svm_rbf",
            "pipeline": svm_pipe,
            "classes": classes,
            "rejection_threshold": svm_threshold,
            "best_params": best_svm_params,
            "segment_sec": segment_sec,
            "feature_dim": int(X.shape[1]),
            "config_snapshot": {
                "audio": cfg["audio"],
                "mfcc": cfg["mfcc"],
                "speaker_encoder_models": cfg.get("speaker_encoder_models", [cfg.get("speaker_encoder_model")]),
                "speaker_encoder_weights": cfg.get("speaker_encoder_weights", [1.0]),
                "unknown_label": cfg["unknown_label"],
            },
        }
        knn_bundle = {
            "model_type": "knn",
            "pipeline": knn_pipe,
            "classes": classes,
            "rejection_threshold": knn_threshold,
            "best_params": best_knn_params,
            "segment_sec": segment_sec,
            "feature_dim": int(X.shape[1]),
            "config_snapshot": {
                "audio": cfg["audio"],
                "mfcc": cfg["mfcc"],
                "speaker_encoder_models": cfg.get("speaker_encoder_models", [cfg.get("speaker_encoder_model")]),
                "speaker_encoder_weights": cfg.get("speaker_encoder_weights", [1.0]),
                "unknown_label": cfg["unknown_label"],
            },
        }
        joblib.dump(svm_bundle, models_dir / "svm_model.joblib")
        joblib.dump(knn_bundle, models_dir / "knn_model.joblib")

        active_info = {
            "active_model_file": "svm_model.joblib",
            "model_type": "svm_rbf",
            "rejection_threshold": svm_threshold,
            "reason": "SVM (RBF) provides calibrated decision_function margins for unknown-reciter rejection and strong generalization on unseen surahs.",
        }
        (models_dir / "active_model.json").write_text(
            json.dumps(active_info, ensure_ascii=False, indent=2),
            encoding="utf-8",
        )

    split_counts = {
        "train_known": int(np.sum(train_mask)),
        "val_known": int(np.sum(val_known_mask)),
        "val_unknown_husary": int(np.sum(val_unk_mask)),
        "test_known": int(np.sum(test_known_mask)),
        "test_unknown_dosari": int(np.sum(test_unk_mask)),
        "total_segments": int(len(segments_df)),
        "per_surah_counts": {
            str(int(s)): int(c) for s, c in segments_df.groupby("surah_num").size().items()
        },
    }

    return {
        "segment_sec": segment_sec,
        "feature_dim": int(X.shape[1]),
        "split_counts": split_counts,
        "timing": {
            "total_feature_extraction_sec": extraction_sec,
            "single_clip_mfcc_ms": round(single_mfcc_ms, 2),
            "svm_train_sec": round(svm_train_sec, 4),
            "svm_single_predict_ms": round(svm_single_pred_ms, 4),
            "knn_train_sec": round(knn_train_sec, 4),
            "knn_single_predict_ms": round(knn_single_pred_ms, 4),
        },
        "svm": {
            "best_params": best_svm_params,
            "train_group_cv_macro_f1": round(best_svm_cv_f1, 4),
            "threshold_tuning": svm_thr_info,
            "val_score_stats": {
                "known_min": round(float(np.min(svm_val_known_scores)), 4),
                "known_median": round(float(np.median(svm_val_known_scores)), 4),
                "known_max": round(float(np.max(svm_val_known_scores)), 4),
                "unknown_min": round(float(np.min(svm_val_thr_unk_scores)), 4) if len(svm_val_thr_unk_scores) > 0 else None,
                "unknown_median": round(float(np.median(svm_val_thr_unk_scores)), 4) if len(svm_val_thr_unk_scores) > 0 else None,
                "unknown_max": round(float(np.max(svm_val_thr_unk_scores)), 4) if len(svm_val_thr_unk_scores) > 0 else None,
            },
            "val": svm_val_eval,
            "test": svm_test_eval,
            "test_simulated_phone_mic": svm_test_mic_eval,
        },
        "knn": {
            "best_params": best_knn_params,
            "train_group_cv_macro_f1": round(best_knn_cv_f1, 4),
            "threshold_tuning": knn_thr_info,
            "val": knn_val_eval,
            "test": knn_test_eval,
        },
    }


def main() -> None:
    import sys

    run_ablation = "--with-ablation" in sys.argv
    cfg = load_config()
    manifest_path = PROJECT_ROOT / "manifest.csv"
    build_manifest(cfg, manifest_path)
    manifest_df = pd.read_csv(manifest_path)

    print("=== Running Primary Experiment (10s segments) ===", flush=True)
    res_10s = run_experiment(
        manifest_df=manifest_df,
        cfg=cfg,
        segment_sec=float(cfg["audio"]["segment_sec"]),
        segments_csv_path=PROJECT_ROOT / "segments_10s.csv",
        save_models=True,
    )

    reports_dir = PROJECT_ROOT / "reports"
    reports_dir.mkdir(parents=True, exist_ok=True)
    full_metrics: dict[str, Any] = {"primary_10s": res_10s}

    if run_ablation:
        print("\n=== Running Ablation Experiment (5s segments) ===", flush=True)
        res_5s = run_experiment(
            manifest_df=manifest_df,
            cfg=cfg,
            segment_sec=float(cfg["audio"]["ablation_segment_sec"]),
            segments_csv_path=PROJECT_ROOT / "segments_5s.csv",
            save_models=False,
        )
        full_metrics["ablation_5s"] = res_5s

    (reports_dir / "metrics.json").write_text(
        json.dumps(full_metrics, ensure_ascii=False, indent=2),
        encoding="utf-8",
    )

    print("\n=== Summary (10s Primary) ===", flush=True)
    print("Split counts:", res_10s["split_counts"])
    print("SVM best params:", res_10s["svm"]["best_params"], "CV Macro-F1:", res_10s["svm"]["train_group_cv_macro_f1"])
    print("SVM Threshold:", res_10s["svm"]["threshold_tuning"])
    print("SVM Test Closed-Set:", res_10s["svm"]["test"]["closed_set"]["accuracy"], "Macro-F1:", res_10s["svm"]["test"]["closed_set"]["macro_f1"])
    print("SVM Test Open-Set Known:", res_10s["svm"]["test"]["open_set_known"])
    print("SVM Test Open-Set Unknown (Al-Dosari):", res_10s["svm"]["test"]["open_set_unknown"])
    print("SVM Test Phone-Mic Known:", res_10s["svm"]["test_simulated_phone_mic"]["open_set_known"])
    print("SVM Test Phone-Mic Unknown:", res_10s["svm"]["test_simulated_phone_mic"]["open_set_unknown"])
    print("KNN best params:", res_10s["knn"]["best_params"], "CV Macro-F1:", res_10s["knn"]["train_group_cv_macro_f1"])
    print("KNN Test Closed-Set:", res_10s["knn"]["test"]["closed_set"]["accuracy"], "Macro-F1:", res_10s["knn"]["test"]["closed_set"]["macro_f1"])
    print("KNN Test Open-Set Unknown (Al-Dosari):", res_10s["knn"]["test"]["open_set_unknown"])

    if run_ablation and "ablation_5s" in full_metrics:
        res_5s = full_metrics["ablation_5s"]
        print("\n=== Summary (5s Ablation) ===")
        print("SVM 5s Test Closed-Set:", res_5s["svm"]["test"]["closed_set"]["accuracy"], "Macro-F1:", res_5s["svm"]["test"]["closed_set"]["macro_f1"])
        print("SVM 5s Test Unknown FAR:", res_5s["svm"]["test"]["open_set_unknown"]["false_accept_rate"])
        print("KNN 5s Test Closed-Set:", res_5s["knn"]["test"]["closed_set"]["accuracy"], "Macro-F1:", res_5s["knn"]["test"]["closed_set"]["macro_f1"])


if __name__ == "__main__":
    main()
