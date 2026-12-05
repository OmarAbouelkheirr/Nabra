from __future__ import annotations

import json
import subprocess
import tempfile
from pathlib import Path

from fastapi.testclient import TestClient

from src.app import app
from src.config import PROJECT_ROOT, load_config


def extract_clip_bytes(input_path: str, start_sec: float, duration_sec: float, fmt: str = "mp3") -> bytes:
    """Cut a short clip from a local audio file using FFmpeg into mp3 or webm (simulated mic)."""
    suffix = f".{fmt}"
    with tempfile.NamedTemporaryFile(delete=False, suffix=suffix) as tmp:
        out_path = Path(tmp.name)

    try:
        if fmt == "webm":
            cmd = [
                "ffmpeg", "-y", "-nostdin", "-hide_banner", "-loglevel", "error",
                "-ss", str(start_sec), "-t", str(duration_sec),
                "-i", input_path,
                "-ac", "1", "-ar", "48000", "-c:a", "libopus",
                str(out_path),
            ]
        elif fmt == "wav_silence":
            cmd = [
                "ffmpeg", "-y", "-nostdin", "-hide_banner", "-loglevel", "error",
                "-f", "lavfi", "-i", "anullsrc=r=16000:cl=mono",
                "-t", str(duration_sec),
                str(out_path.with_suffix(".wav")),
            ]
            out_path = out_path.with_suffix(".wav")
        else:
            cmd = [
                "ffmpeg", "-y", "-nostdin", "-hide_banner", "-loglevel", "error",
                "-ss", str(start_sec), "-t", str(duration_sec),
                "-i", input_path,
                "-acodec", "libmp3lame", "-q:a", "4",
                str(out_path),
            ]
        proc = subprocess.run(cmd, capture_output=True, check=False)
        if proc.returncode != 0:
            raise RuntimeError(proc.stderr.decode("utf-8", errors="replace"))
        return out_path.read_bytes()
    finally:
        out_path.unlink(missing_ok=True)


def main() -> None:
    cfg = load_config()
    audio_root = Path(cfg["audio_root"])

    client = TestClient(app)

    # 1. Health check
    health_resp = client.get("/api/health")
    assert health_resp.status_code == 200, f"Health failed: {health_resp.text}"
    health_data = health_resp.json()
    print("Health:", health_data)

    # 2. Index HTML check
    home_resp = client.get("/")
    assert home_resp.status_code == 200
    assert "اسمع بالمايك" in home_resp.text
    assert "اختار ملف صوتي" in home_resp.text

    # 3. Test uploaded files (10s clips from test surahs 88 and 89 for all reciters in manifest)
    import pandas as pd

    manifest_df = pd.read_csv(PROJECT_ROOT / "manifest.csv")
    test_manifest = manifest_df[manifest_df["split"] == "test"].drop_duplicates(
        subset=["reciter_name"], keep="first"
    )
    upload_cases = [
        (
            row.reciter_name if bool(row.is_known) else f"{row.reciter_name} (غير معروف)",
            str(row.file_path),
            25.0,
            bool(row.is_known),
        )
        for row in test_manifest.itertuples(index=False)
    ]

    upload_results = []
    for expected_label, fpath, start_s, expected_known in upload_cases:
        clip_bytes = extract_clip_bytes(fpath, start_s, 10.0, fmt="mp3")
        resp = client.post(
            "/api/predict",
            files={"file": ("test_clip.mp3", clip_bytes, "audio/mpeg")},
            data={"source": "upload"},
        )
        assert resp.status_code == 200, f"Upload predict failed: {resp.text}"
        data = resp.json()
        passed = (
            (data["is_known"] is True and data["reciter_name"] == expected_label)
            if expected_known
            else (data["is_known"] is False and data["reciter_name"] == cfg["unknown_label"])
        )
        upload_results.append(
            {
                "case": expected_label,
                "source_file": fpath,
                "start_sec": start_s,
                "expected_known": expected_known,
                "predicted": data["reciter_name"],
                "is_known": data["is_known"],
                "ranking_score": data["ranking_score"],
                "elapsed_ms": data["elapsed_ms"],
                "passed": passed,
            }
        )
        print(f"[UPLOAD] {expected_label} -> {data['reciter_name']} (score={data['ranking_score']}, pass={passed})")

    # 4. Simulated mic tests (10s WebM/Opus, same format as Chrome MediaRecorder)
    husary_test_file = str(
        manifest_df[(manifest_df["split"] == "test") & (manifest_df["reciter_name"] == "محمود خليل الحصري")].iloc[0]["file_path"]
    )
    sim_mic_cases = [
        ("عبد الباسط عبد الصمد", str(audio_root / "عبد الباسط" / "088.mp3"), 30.0, True),
        ("مشاري العفاسي", str(audio_root / "مشاري راشد" / "88 الغاشية.mp3"), 25.0, True),
        ("ياسر الدوسري", str(audio_root / "ياسر الدوسري" / "089.mp3"), 35.0, True),
        ("محمود خليل الحصري", husary_test_file, 35.0, True),
    ]

    sim_mic_results = []
    for expected_label, fpath, start_s, expected_known in sim_mic_cases:
        clip_bytes = extract_clip_bytes(fpath, start_s, 10.0, fmt="webm")
        resp = client.post(
            "/api/predict",
            files={"file": ("mic_recording.webm", clip_bytes, "audio/webm")},
            data={"source": "mic"},
        )
        assert resp.status_code == 200, f"Sim-mic predict failed: {resp.text}"
        data = resp.json()
        passed = (
            (data["is_known"] is True and data["reciter_name"] == expected_label)
            if expected_known
            else (data["is_known"] is False and data["reciter_name"] == cfg["unknown_label"])
        )
        sim_mic_results.append(
            {
                "case": expected_label,
                "source_file": fpath,
                "start_sec": start_s,
                "format": "audio/webm (Opus, simulated mic)",
                "expected_known": expected_known,
                "predicted": data["reciter_name"],
                "is_known": data["is_known"],
                "ranking_score": data["ranking_score"],
                "elapsed_ms": data["elapsed_ms"],
                "passed": passed,
            }
        )
        print(f"[SIM-MIC WebM] {expected_label} -> {data['reciter_name']} (score={data['ranking_score']}, pass={passed})")

    # 5. Silence rejection test
    silence_bytes = extract_clip_bytes("", 0.0, 5.0, fmt="wav_silence")
    sil_resp = client.post(
        "/api/predict",
        files={"file": ("silence.wav", silence_bytes, "audio/wav")},
        data={"source": "mic"},
    )
    silence_rejected = sil_resp.status_code == 422
    print(f"[SILENCE CHECK] status={sil_resp.status_code}, rejected={silence_rejected}")

    out = {
        "health": health_data,
        "upload_tests": upload_results,
        "simulated_mic_tests": sim_mic_results,
        "silence_rejection_passed": silence_rejected,
        "real_hardware_mic_tested": False,
        "real_hardware_mic_note": "Automated tests used WebM/Opus simulated mic audio; live speaker+microphone testing should be run manually on Windows in a browser at http://127.0.0.1:8767.",
    }
    reports_dir = PROJECT_ROOT / "reports"
    reports_dir.mkdir(parents=True, exist_ok=True)
    (reports_dir / "e2e_results.json").write_text(
        json.dumps(out, ensure_ascii=False, indent=2),
        encoding="utf-8",
    )
    print("Saved reports/e2e_results.json")


if __name__ == "__main__":
    main()
