"""Export the trained One-vs-Rest RBF SVM to compact QSVM v2 (deduplicated SV pool + float16)."""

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
    pool_f64: np.ndarray,
    pool_norm2: np.ndarray,
    estimators: list[dict],
    embedding: np.ndarray,
) -> np.ndarray:
    x = embedding.astype(np.float64)
    x_norm = float(np.dot(x, x))
    dots = pool_f64 @ x
    dists = pool_norm2 + x_norm - 2.0 * dots
    kernels = np.exp(-gamma * dists)
    scores = np.empty(len(estimators), dtype=np.float64)
    for i, est in enumerate(estimators):
        scores[i] = float(np.dot(est["dual64"], kernels[est["indices"]]) + est["intercept"])
    return scores


def main() -> None:
    bundle = joblib.load(BUNDLE_PATH)
    pipe = bundle["pipeline"]
    clf = pipe.named_steps["clf"]
    classes = [str(name) for name in clf.classes_]

    # Always read the resolved numeric gamma from fitted sklearn estimators
    # (works whether best_params["gamma"] is a float or "scale").
    gamma = float(getattr(clf.estimators_[0], "_gamma", 0.0))
    if gamma <= 0:
        raw_g = bundle["best_params"]["gamma"]
        if isinstance(raw_g, (int, float)) and raw_g > 0:
            gamma = float(raw_g)
        else:
            raise SystemExit(f"Expected a numeric RBF gamma, got {raw_g}")

    threshold = float(bundle["rejection_threshold"])
    unknown = str(bundle.get("config_snapshot", {}).get("unknown_label", "القارئ غير معروف"))
    dim = int(bundle["feature_dim"])

    # Deduplicate support vectors across all binary OvR estimators into one shared pool
    sv_key_to_idx: dict[bytes, int] = {}
    unique_sv_rows: list[np.ndarray] = []
    packed: list[dict] = []
    total_raw_svs = 0

    for estimator in clf.estimators_:
        sv = np.ascontiguousarray(estimator.support_vectors_, dtype=np.float32)
        dual = np.ascontiguousarray(estimator.dual_coef_.reshape(-1), dtype=np.float32)
        if sv.shape[1] != dim or dual.shape[0] != sv.shape[0]:
            raise SystemExit(f"Unexpected SVM shapes: {sv.shape} {dual.shape}")
        total_raw_svs += sv.shape[0]

        indices = np.empty(sv.shape[0], dtype=np.uint32)
        for r_i in range(sv.shape[0]):
            row = sv[r_i]
            key = row.tobytes()
            idx = sv_key_to_idx.get(key)
            if idx is None:
                idx = len(unique_sv_rows)
                sv_key_to_idx[key] = idx
                unique_sv_rows.append(row)
            indices[r_i] = idx

        packed.append(
            {
                "indices": indices,
                "dual32": dual,
                "dual64": dual.astype(np.float64),
                "intercept": float(estimator.intercept_[0]),
            }
        )

    pool_f32 = np.ascontiguousarray(np.vstack(unique_sv_rows), dtype=np.float32)
    pool_f16 = np.ascontiguousarray(pool_f32.astype(np.float16))
    pool_dequant64 = pool_f16.astype(np.float32).astype(np.float64)
    pool_norm2 = np.sum(pool_dequant64 * pool_dequant64, axis=1)

    # Verify float16 + deduplicated pool matches scikit-learn accurately on random unit probes
    rng = np.random.default_rng(0)
    max_abs = 0.0
    for _ in range(5):
        probe = rng.normal(size=dim)
        probe = probe / np.linalg.norm(probe)
        reference = pipe.decision_function(probe.reshape(1, -1))[0]
        exported = decision_scores_v2(gamma, pool_dequant64, pool_norm2, packed, probe)
        max_abs = max(max_abs, float(np.max(np.abs(reference - exported))))
    if max_abs > 5e-3:
        raise SystemExit(f"Exported QSVM v2 drifted too far from scikit-learn (max abs diff {max_abs})")

    OUT_PATH.parent.mkdir(parents=True, exist_ok=True)
    with OUT_PATH.open("wb") as handle:
        handle.write(b"QSVM")
        handle.write(struct.pack("<I", 3))  # version 3: shared deduplicated float16 SV pool
        handle.write(struct.pack("<I", len(classes)))
        handle.write(struct.pack("<I", dim))
        handle.write(struct.pack("<I", pool_f16.shape[0]))
        handle.write(struct.pack("<f", gamma))
        handle.write(struct.pack("<d", threshold))
        unknown_bytes = unknown.encode("utf-8")
        handle.write(struct.pack("<H", len(unknown_bytes)))
        handle.write(unknown_bytes)
        handle.write(pool_f16.view(np.uint16).tobytes(order="C"))
        for name, est in zip(classes, packed):
            raw = name.encode("utf-8")
            handle.write(struct.pack("<H", len(raw)))
            handle.write(raw)
            handle.write(struct.pack("<I", est["indices"].shape[0]))
            handle.write(struct.pack("<d", est["intercept"]))
            handle.write(est["indices"].tobytes(order="C"))
            handle.write(est["dual32"].tobytes(order="C"))

    size_mb = OUT_PATH.stat().st_size / (1024 * 1024)
    v1_est_mb = (total_raw_svs * dim * 4) / (1024 * 1024)
    print(
        f"Wrote QSVM v3 {OUT_PATH} ({size_mb:.2f} MB vs v1 ~{v1_est_mb:.2f} MB, "
        f"{pool_f16.shape[0]}/{total_raw_svs} unique SVs, dim={dim}, gamma={gamma:.4f}, "
        f"sklearn max abs diff={max_abs:.3e})"
    )


if __name__ == "__main__":
    sys.exit(main())
