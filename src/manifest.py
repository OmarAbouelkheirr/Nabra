from __future__ import annotations

import csv
import re
import subprocess
from pathlib import Path
from typing import Any

from .config import PROJECT_ROOT, load_config

AUDIO_EXTENSIONS = {".mp3", ".wav", ".m4a", ".ogg", ".flac", ".aac", ".wma", ".webm"}
SURAH_NUM_RE = re.compile(r"^(\d+)")

ARABIC_SURAH_NAMES: dict[int, list[str]] = {
    19: ["مريم"],
    36: ["يس", "ياسين"],
    50: ["ق"],
    55: ["الرحمن"],
    67: ["الملك", "لملك", "تبارك"],
    71: ["نوح"],
    72: ["الجن"],
    73: ["المزمل"],
    75: ["القيامة", "القيامه"],
    76: ["الانسان", "الإنسان"],
    78: ["النبا", "النبأ"],
    79: ["النازعات"],
    85: ["البروج"],
    88: ["الغاشية", "الغاشيه"],
    89: ["الفجر"],
}


def _norm_arabic(text: str) -> str:
    return (
        text.replace("أ", "ا")
        .replace("إ", "ا")
        .replace("آ", "ا")
        .replace("ة", "ه")
        .replace("ى", "ي")
        .strip()
    )


def parse_surah_number(filename: str) -> int | None:
    stem = Path(filename).stem.strip()
    match = SURAH_NUM_RE.match(stem)
    if match:
        return int(match.group(1))
    norm_stem = _norm_arabic(stem)
    for num, names in ARABIC_SURAH_NAMES.items():
        for nm in names:
            nn = _norm_arabic(nm)
            if norm_stem == nn or re.search(rf"(?:^|[\s_\-]){re.escape(nn)}(?:$|[\s_\-])", norm_stem):
                return num
    return None


def probe_duration_seconds(file_path: Path) -> float:
    cmd = [
        "ffprobe",
        "-v",
        "error",
        "-show_entries",
        "format=duration",
        "-of",
        "default=noprint_wrappers=1:nokey=1",
        str(file_path),
    ]
    proc = subprocess.run(cmd, capture_output=True, text=True, check=False)
    if proc.returncode != 0:
        return 0.0
    try:
        return round(float(proc.stdout.strip()), 3)
    except ValueError:
        return 0.0


def build_manifest(cfg: dict[str, Any] | None = None, output_path: Path | None = None) -> list[dict[str, Any]]:
    cfg = cfg or load_config()
    audio_root = Path(cfg["audio_root"])
    out_csv = output_path or (PROJECT_ROOT / "manifest.csv")

    splits_cfg: dict[str, list[int]] = cfg["splits"]
    role_to_allowed_splits = {
        "known": ["train", "val", "test"],
        "unknown_val": ["val"],
        "unknown_test": ["test"],
    }

    rows: list[dict[str, Any]] = []
    duplicate_warnings: list[str] = []
    missing_warnings: list[str] = []

    train_surahs = splits_cfg["train"]
    val_surahs = splits_cfg["val"]
    test_surahs = splits_cfg["test"]

    for rec in cfg["reciters"]:
        reciter_name = rec["name"]
        folder_name = rec["folder"]
        role = rec["role"]
        split_mode = rec.get("split_mode", "by_surah")
        folder_path = audio_root / folder_name

        if split_mode == "single_file":
            # Single long recording split into disjoint chronological time blocks (zero overlap across train/val/test)
            file_rel = rec.get("file", folder_name)
            single_path = Path(file_rel)
            if not single_path.is_absolute():
                single_path = audio_root / file_rel
            if not single_path.exists():
                raise FileNotFoundError(f"Single audio file not found: {single_path}")

            total_dur = probe_duration_seconds(single_path)
            slot_assignments: list[tuple[str, int]] = (
                [("train", s) for s in train_surahs]
                + [("val", s) for s in val_surahs]
                + [("test", s) for s in test_surahs]
            )
            n_slots = len(slot_assignments)
            block_sec = total_dur / n_slots
            for idx_slot, (split_name, slot_surah) in enumerate(slot_assignments):
                t_start = round(idx_slot * block_sec, 3)
                t_end = round((idx_slot + 1) * block_sec, 3)
                rows.append(
                    {
                        "file_path": str(single_path),
                        "reciter_name": reciter_name,
                        "folder_name": folder_name,
                        "role": role,
                        "is_known": role == "known",
                        "surah_num": slot_surah,
                        "split": split_name,
                        "duration_sec": round(t_end - t_start, 3),
                        "candidate_count": 1,
                        "duplicate_notes": f"single_file_block:{t_start}-{t_end}",
                    }
                )
            continue

        if not folder_path.exists():
            raise FileNotFoundError(f"Reciter folder not found: {folder_path}")

        exclude_set = {str(name).strip().lower() for name in rec.get("exclude_files", [])}
        all_audio = [
            item
            for item in sorted(folder_path.rglob("*"))
            if item.is_file()
            and item.suffix.lower() in AUDIO_EXTENSIONS
            and item.name.strip().lower() not in exclude_set
        ]

        if split_mode == "by_file":
            # For reciters with selected recordings (not full 114 surahs):
            # deduplicate exact copy files (`_(1)`, identical size/duration) and pick distinct files
            # (preferring longer recordings), assigned strictly by file (zero train/val/test leakage!).
            # Group Windows duplicate copies like `foo_(1).mp3` or `foo (1).mp3` with `foo.mp3`
            # and keep the highest-bitrate (largest file size) copy.
            stem_groups: dict[str, list[Path]] = {}
            for p in all_audio:
                stem_l = p.stem.strip().lower()
                base_stem = re.sub(r"[\s_]*\(\d+\)$", "", stem_l).strip()
                stem_groups.setdefault(base_stem, []).append(p)

            deduped_audio: list[Path] = []
            seen_sizes: set[int] = set()
            for base_stem, group in stem_groups.items():
                group.sort(key=lambda p: (-p.stat().st_size, p.name))
                winner = group[0]
                for loser in group[1:]:
                    duplicate_warnings.append(f"{reciter_name}: skipped lower/copy duplicate {loser.name} (kept {winner.name})")
                fsize = winner.stat().st_size
                if fsize in seen_sizes:
                    duplicate_warnings.append(f"{reciter_name}: skipped exact-size duplicate {winner.name}")
                    continue
                seen_sizes.add(fsize)
                deduped_audio.append(winner)

            with_dur_raw = [(p, probe_duration_seconds(p)) for p in deduped_audio]
            # Also skip recordings with near-identical duration (e.g. re-tagged duplicate MP3s)
            seen_durs: set[float] = set()
            with_dur_unique: list[tuple[Path, float]] = []
            for p, d in sorted(with_dur_raw, key=lambda item: (-item[1], item[0].name)):
                d_key = round(d, 1)
                if d_key > 0 and d_key in seen_durs:
                    duplicate_warnings.append(f"{reciter_name}: skipped identical-duration duplicate {p.name} ({d}s)")
                    continue
                seen_durs.add(d_key)
                with_dur_unique.append((p, d))

            with_dur = [(p, d) for p, d in with_dur_unique if d >= 110.0]
            needed_total = len(train_surahs) + len(val_surahs) + len(test_surahs)
            if len(with_dur) < needed_total:
                with_dur = [(p, d) for p, d in with_dur_unique if d >= 60.0]

            # Sort by duration descending so reciters with few files keep their longest/richest recordings
            with_dur.sort(key=lambda item: (-item[1], item[0].name))
            selected = with_dur[:needed_total]

            n_sel = len(selected)
            if n_sel >= needed_total:
                slot_assignments: list[tuple[str, int]] = (
                    [("train", s) for s in train_surahs]
                    + [("val", s) for s in val_surahs]
                    + [("test", s) for s in test_surahs]
                )
            elif n_sel >= 3:
                # Keep 1 distinct file for val, 1 distinct file for test, and all remaining (longest) files for train
                n_train_files = n_sel - 2
                slot_assignments = (
                    [("train", train_surahs[i % len(train_surahs)]) for i in range(n_train_files)]
                    + [("val", val_surahs[0]), ("test", test_surahs[0])]
                )
            else:
                missing_warnings.append(
                    f"{reciter_name} ({folder_name}): only {n_sel} usable files found (<3)"
                )
                slot_assignments = [("train", train_surahs[i % len(train_surahs)]) for i in range(n_sel)]

            for (chosen, dur), (split_name, slot_surah) in zip(selected, slot_assignments):
                rows.append(
                    {
                        "file_path": str(chosen),
                        "reciter_name": reciter_name,
                        "folder_name": folder_name,
                        "role": role,
                        "is_known": role == "known",
                        "surah_num": slot_surah,
                        "split": split_name,
                        "duration_sec": dur,
                        "candidate_count": 1,
                        "duplicate_notes": "by_file_split",
                    }
                )
            continue

        # Standard by_surah mode: index audio files by leading surah number or Arabic surah name
        surah_candidates: dict[int, list[Path]] = {}
        for item in all_audio:
            surah_num = parse_surah_number(item.name)
            if surah_num is not None:
                surah_candidates.setdefault(surah_num, []).append(item)

        for split_name in role_to_allowed_splits[role]:
            for surah_num in splits_cfg[split_name]:
                candidates = surah_candidates.get(surah_num, [])
                if not candidates:
                    missing_warnings.append(f"Missing surah {surah_num} for {reciter_name} ({folder_name})")
                    continue

                duplicate_note = ""
                if len(candidates) > 1:
                    candidates_sorted = sorted(
                        candidates,
                        key=lambda p: (p.parent != folder_path, -p.stat().st_size, p.name),
                    )
                    chosen = candidates_sorted[0]
                    others = [str(c) for c in candidates_sorted[1:]]
                    duplicate_note = f"Multiple candidates ({len(candidates)}); selected {chosen.name}; skipped: {'; '.join(others)}"
                    duplicate_warnings.append(f"{reciter_name} surah {surah_num}: {duplicate_note}")
                else:
                    chosen = candidates[0]

                duration_sec = probe_duration_seconds(chosen)
                rows.append(
                    {
                        "file_path": str(chosen),
                        "reciter_name": reciter_name,
                        "folder_name": folder_name,
                        "role": role,
                        "is_known": role == "known",
                        "surah_num": surah_num,
                        "split": split_name,
                        "duration_sec": duration_sec,
                        "candidate_count": len(candidates),
                        "duplicate_notes": duplicate_note,
                    }
                )

    fieldnames = [
        "file_path",
        "reciter_name",
        "folder_name",
        "role",
        "is_known",
        "surah_num",
        "split",
        "duration_sec",
        "candidate_count",
        "duplicate_notes",
    ]
    with out_csv.open("w", encoding="utf-8-sig", newline="") as f:
        writer = csv.DictWriter(f, fieldnames=fieldnames)
        writer.writeheader()
        writer.writerows(rows)

    print(f"Manifest saved to: {out_csv} ({len(rows)} rows)")
    if duplicate_warnings:
        print("Duplicate candidate warnings:")
        for w in duplicate_warnings:
            print("  -", w)
    else:
        print("Duplicate candidate check: 0 duplicates found.")

    if missing_warnings:
        print("Missing file warnings:")
        for w in missing_warnings:
            print("  -", w)
    else:
        print("Missing file check: 0 missing files.")

    return rows


if __name__ == "__main__":
    build_manifest()
