"""Download Abdou/quran-asr-small and Abdou/quran-asr-tiny INT8 ONNX models for evaluation."""
from __future__ import annotations

import hashlib
import json
import os
import urllib.request
from pathlib import Path

BASE_DIR = Path(__file__).resolve().parent
MODELS_DIR = BASE_DIR / "models"

MODELS = {
    "small": {
        "repo": "Abdou/quran-asr-small",
        "files": ["model.int8.onnx", "tokens.txt", "LICENSE"],
    },
    "tiny": {
        "repo": "Abdou/quran-asr-tiny",
        "files": ["model.int8.onnx", "tokens.txt", "LICENSE"],
    },
}


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def download_file(url: str, dest: Path) -> None:
    dest.parent.mkdir(parents=True, exist_ok=True)
    if dest.exists() and dest.stat().st_size > 0:
        print(f"  [cached] {dest.name} ({dest.stat().st_size / (1024 * 1024):.2f} MB)")
        return
    tmp = dest.with_suffix(dest.suffix + ".tmp")
    print(f"  [downloading] {url} -> {dest}")
    req = urllib.request.Request(url, headers={"User-Agent": "Nabra-Quran-Research/1.0"})
    with urllib.request.urlopen(req, timeout=120) as resp, tmp.open("wb") as out:
        while True:
            chunk = resp.read(1 << 20)
            if not chunk:
                break
            out.write(chunk)
    os.replace(tmp, dest)
    print(f"  [done] {dest.name} ({dest.stat().st_size / (1024 * 1024):.2f} MB)")


def main() -> None:
    manifest: dict[str, dict] = {}
    for key, info in MODELS.items():
        repo = info["repo"]
        target_dir = MODELS_DIR / key
        print(f"=== {key} ({repo}) ===")
        entry: dict[str, object] = {"repo": repo, "files": {}}
        for fname in info["files"]:
            url = f"https://huggingface.co/{repo}/resolve/main/{fname}"
            dest = target_dir / fname
            download_file(url, dest)
            entry["files"][fname] = {
                "size_bytes": dest.stat().st_size,
                "sha256": sha256_file(dest),
            }
        manifest[key] = entry
    manifest_path = MODELS_DIR / "models_manifest.json"
    manifest_path.write_text(json.dumps(manifest, indent=2), encoding="utf-8")
    print(f"\nSaved manifest to {manifest_path}")


if __name__ == "__main__":
    main()
