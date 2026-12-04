"""Export the trained One-vs-Rest RBF SVM to a compact deduplicated float16 binary (QSVM v2)."""

from __future__ import annotations

import struct
import sys
from pathlib import Path

import joblib
import numpy as np

PROJECT_ROOT = Path(__file__).resolve().parents[1]
BUNDLE_PATH = PROJECT_ROOT / "models" / "svm_model.joblib"
OUT_PATH = PROJECT_ROOT / "android_app" / "assets" / "models" / "svm_ovr.bin"


def decision_scores_v2(
    gamma: float,
    unique_sv_f16: np.ndarray,
    estimators: list[dict],
    embeddings: np.ndarray,
) -> np.ndarray:
    x = embeddings.astype(np.float64)
    sv = unique_sv_f16.astype(np.float64)
    x_norm = np.sum(x * x, axis=1, keepdims=True)
    sv_norm = np.sum(sv * sv, axis=1)[None, :]
    kernels = np.exp(-gamma * (x_norm + sv_norm - 2.0 * (x @ sv.T)))
    scores = np.empty((x.shape[0], len(estimators)), dtype=np.float64)
    for i, est in enumerate(estimators):
        scores[:, i] = kernels[:, est["indices"]] @ est["dual"].astype(np.float64) + est["intercept"]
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

    raw_blocks: list[np.ndarray] = []
    counts: list[int] = []
    for estimator in clf.estimators_:
        sv = np.ascontiguousarray(estimator.support_vectors_, dtype=np.float32)
        dual = np.ascontiguousarray(estimator.dual_coef_.reshape(-1), dtype=np.float32)
        if sv.shape[1] != dim or dual.shape[0] != sv.shape[0]:
            raise SystemExit(f"Unexpected SVM shapes: {sv.shape} {dual.shape}")
        raw_blocks.append(sv)
        counts.append(sv.shape[0])

    stacked = np.vstack(raw_blocks)
    unique_f32, inverse = np.unique(stacked, axis=0, return_inverse=True)
    unique_f16 = np.ascontiguousarray(unique_f32, dtype="<f2")

    packed: list[dict] = []
    offset = 0
    for estimator, count in zip(clf.estimators_, counts):
        indices = np.ascontiguousarray(inverse[offset : offset + count], dtype="<u4")
        offset += count
        dual = np.ascontiguousarray(estimator.dual_coef_.reshape(-1), dtype="<f4")
        packed.append(
            {
                "indices": indices,
                "dual": dual,
                "intercept": float(estimator.intercept_[0]),
            }
        )

    rng = np.random.default_rng(0)
    probe_idx = rng.choice(unique_f32.shape[0], size=min(100, unique_f32.shape[0]), replace=False)
    probes = unique_f32[probe_idx].astype(np.float64) + rng.normal(0.0, 0.01, size=(len(probe_idx), dim))
    probes /= np.linalg.norm(probes, axis=1, keepdims=True)
    reference = pipe.decision_function(probes)
    exported = decision_scores_v2(gamma, unique_f16, packed, probes)
    max_abs = float(np.max(np.abs(reference - exported)))
    argmax_match = float(np.mean(np.argmax(reference, axis=1) == np.argmax(exported, axis=1)))
    if max_abs > 5e-3 or argmax_match < 1.0:
        raise SystemExit(
            f"Exported SVM v2 mismatch: max_abs={max_abs:.4e}, argmax_match={argmax_match:.4f}"
        )

    OUT_PATH.parent.mkdir(parents=True, exist_ok=True)
    with OUT_PATH.open("wb") as handle:
        handle.write(b"QSVM")
        handle.write(struct.pack("<I", 2))
        handle.write(struct.pack("<I", len(classes)))
        handle.write(struct.pack("<I", dim))
        handle.write(struct.pack("<f", gamma))
        handle.write(struct.pack("<d", threshold))
        unknown_bytes = unknown.encode("utf-8")
        handle.write(struct.pack("<H", len(unknown_bytes)))
        handle.write(unknown_bytes)
        handle.write(struct.pack("<I", unique_f16.shape[0]))
        handle.write(unique_f16.tobytes(order="C"))
        for name, est in zip(classes, packed):
            raw = name.encode("utf-8")
            handle.write(struct.pack("<H", len(raw)))
            handle.write(raw)
            handle.write(struct.pack("<I", est["indices"].shape[0]))
            handle.write(struct.pack("<d", est["intercept"]))
            handle.write(est["indices"].tobytes(order="C"))
            handle.write(est["dual"].tobytes(order="C"))

    size_mb = OUT_PATH.stat().st_size / (1024 * 1024)
    print(
        f"Wrote {OUT_PATH} ({size_mb:.2f} MB, {unique_f16.shape[0]} unique SVs vs {stacked.shape[0]} raw), "
        f"sklearn max_abs={max_abs:.3e}, argmax_match={argmax_match:.4f}"
    )


if __name__ == "__main__":
    sys.exit(main())
