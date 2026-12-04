"""Export the trained One-vs-Rest RBF SVM to a compact binary the Android app scores locally."""

from __future__ import annotations

import struct
import sys
from pathlib import Path

import joblib
import numpy as np

PROJECT_ROOT = Path(__file__).resolve().parents[1]
BUNDLE_PATH = PROJECT_ROOT / "models" / "svm_model.joblib"
OUT_PATH = PROJECT_ROOT / "android_app" / "assets" / "models" / "svm_ovr.bin"


def decision_scores(gamma: float, estimators: list[dict], embedding: np.ndarray) -> np.ndarray:
    x = embedding.astype(np.float64)
    x_norm = float(np.dot(x, x))
    scores = np.empty(len(estimators), dtype=np.float64)
    for i, est in enumerate(estimators):
        sv = est["sv"]
        dots = sv @ x
        dist = est["sv_norm2"] + x_norm - 2.0 * dots
        kernels = np.exp(-gamma * dist)
        scores[i] = float(np.dot(est["dual"], kernels) + est["intercept"])
    return scores


def main() -> None:
    bundle = joblib.load(BUNDLE_PATH)
    pipe = bundle["pipeline"]
    clf = pipe.named_steps["clf"]
    classes = [str(name) for name in clf.classes_]
    gamma = float(bundle["best_params"]["gamma"])
    if gamma <= 0:
        raise SystemExit(f"Expected a numeric RBF gamma, got {gamma}")

    threshold = float(bundle["rejection_threshold"])
    unknown = "القارئ غير معروف"
    dim = int(bundle["feature_dim"])

    packed: list[dict] = []
    for estimator in clf.estimators_:
        sv = np.ascontiguousarray(estimator.support_vectors_, dtype=np.float32)
        dual = np.ascontiguousarray(estimator.dual_coef_.reshape(-1), dtype=np.float32)
        if sv.shape[1] != dim or dual.shape[0] != sv.shape[0]:
            raise SystemExit(f"Unexpected SVM shapes: {sv.shape} {dual.shape}")
        sv64 = sv.astype(np.float64)
        packed.append(
            {
                "sv": sv64,
                "dual": dual.astype(np.float64),
                "intercept": float(estimator.intercept_[0]),
                "sv_norm2": np.sum(sv64 * sv64, axis=1),
                "sv32": sv,
                "dual32": dual,
            }
        )

    rng = np.random.default_rng(0)
    probe = rng.normal(size=dim)
    probe = probe / np.linalg.norm(probe)
    reference = pipe.decision_function(probe.reshape(1, -1))[0]
    exported = decision_scores(gamma, packed, probe)
    max_abs = float(np.max(np.abs(reference - exported)))
    if max_abs > 1e-4:
        raise SystemExit(f"Exported SVM does not match scikit-learn (max abs diff {max_abs})")

    OUT_PATH.parent.mkdir(parents=True, exist_ok=True)
    with OUT_PATH.open("wb") as handle:
        handle.write(b"QSVM")
        handle.write(struct.pack("<I", 1))
        handle.write(struct.pack("<I", len(classes)))
        handle.write(struct.pack("<I", dim))
        handle.write(struct.pack("<f", gamma))
        handle.write(struct.pack("<d", threshold))
        unknown_bytes = unknown.encode("utf-8")
        handle.write(struct.pack("<H", len(unknown_bytes)))
        handle.write(unknown_bytes)
        for name, est in zip(classes, packed):
            raw = name.encode("utf-8")
            handle.write(struct.pack("<H", len(raw)))
            handle.write(raw)
            handle.write(struct.pack("<I", est["sv32"].shape[0]))
            handle.write(struct.pack("<d", est["intercept"]))
            handle.write(est["dual32"].tobytes(order="C"))
            handle.write(est["sv32"].tobytes(order="C"))

    size_mb = OUT_PATH.stat().st_size / (1024 * 1024)
    print(f"Wrote {OUT_PATH} ({size_mb:.1f} MB), sklearn match max abs diff {max_abs:.3e}")


if __name__ == "__main__":
    sys.exit(main())
