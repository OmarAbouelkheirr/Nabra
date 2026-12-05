from __future__ import annotations

import subprocess
import tempfile
from pathlib import Path
from typing import Any

import numpy as np
from scipy.fft import dct
from scipy.signal import butter, fftconvolve, filtfilt, stft


def _hz_to_mel_slaney(freq_hz: np.ndarray | float) -> np.ndarray:
    """Slaney Mel scale (matching librosa default htk=False)."""
    freq = np.asarray(freq_hz, dtype=np.float64)
    f_min = 0.0
    f_sp = 200.0 / 3.0
    min_log_hz = 1000.0
    min_log_mel = (min_log_hz - f_min) / f_sp
    logstep = np.log(6.4) / 27.0

    mels = (freq - f_min) / f_sp
    log_mask = freq >= min_log_hz
    mels = np.where(log_mask, min_log_mel + np.log(np.maximum(freq, min_log_hz) / min_log_hz) / logstep, mels)
    return mels


def _mel_to_hz_slaney(mels: np.ndarray | float) -> np.ndarray:
    mels_arr = np.asarray(mels, dtype=np.float64)
    f_min = 0.0
    f_sp = 200.0 / 3.0
    min_log_hz = 1000.0
    min_log_mel = (min_log_hz - f_min) / f_sp
    logstep = np.log(6.4) / 27.0

    freqs = f_min + f_sp * mels_arr
    log_mask = mels_arr >= min_log_mel
    freqs = np.where(log_mask, min_log_hz * np.exp(logstep * (mels_arr - min_log_mel)), freqs)
    return freqs


_MEL_FB_CACHE: dict[tuple[int, int, int, float, float], np.ndarray] = {}


def _get_mel_filterbank(
    sr: int,
    n_fft: int,
    n_mels: int = 128,
    fmin: float = 0.0,
    fmax: float | None = None,
) -> np.ndarray:
    fmax_val = float(fmax if fmax is not None else sr / 2.0)
    key = (sr, n_fft, n_mels, float(fmin), fmax_val)
    if key in _MEL_FB_CACHE:
        return _MEL_FB_CACHE[key]

    n_freqs = 1 + n_fft // 2
    fftfreqs = np.linspace(0.0, sr / 2.0, n_freqs, dtype=np.float64)
    mel_min = _hz_to_mel_slaney(fmin)
    mel_max = _hz_to_mel_slaney(fmax_val)
    mel_pts = np.linspace(mel_min, mel_max, n_mels + 2, dtype=np.float64)
    mel_f = _mel_to_hz_slaney(mel_pts)
    fdiff = np.diff(mel_f)

    ramps = mel_f[:, None] - fftfreqs[None, :]
    weights = np.zeros((n_mels, n_freqs), dtype=np.float64)
    for i in range(n_mels):
        lower = -ramps[i] / fdiff[i]
        upper = ramps[i + 2] / fdiff[i + 1]
        weights[i] = np.maximum(0.0, np.minimum(lower, upper))

    # Slaney area normalization
    enorm = 2.0 / (mel_f[2 : n_mels + 2] - mel_f[:n_mels])
    weights *= enorm[:, None]
    _MEL_FB_CACHE[key] = weights
    return weights


def decode_audio_file_ffmpeg(file_path: str | Path, sample_rate: int = 16000) -> np.ndarray:
    """Decode any audio file to mono float32 PCM at `sample_rate` Hz using FFmpeg."""
    cmd = [
        "ffmpeg",
        "-nostdin",
        "-hide_banner",
        "-loglevel",
        "error",
        "-i",
        str(file_path),
        "-ac",
        "1",
        "-ar",
        str(sample_rate),
        "-f",
        "f32le",
        "-vn",
        "pipe:1",
    ]
    proc = subprocess.run(cmd, capture_output=True, check=False)
    if proc.returncode != 0:
        err = proc.stderr.decode("utf-8", errors="replace").strip()
        raise RuntimeError(f"FFmpeg failed decoding {file_path}: {err}")
    samples = np.frombuffer(proc.stdout, dtype=np.float32).copy()
    return samples


def decode_audio_bytes_ffmpeg(
    audio_bytes: bytes,
    suffix: str = ".webm",
    sample_rate: int = 16000,
) -> np.ndarray:
    """Decode uploaded or microphone audio bytes to mono float32 PCM at `sample_rate` Hz via FFmpeg."""
    safe_suffix = suffix if suffix.startswith(".") else f".{suffix}"
    with tempfile.NamedTemporaryFile(delete=False, suffix=safe_suffix) as tmp:
        tmp.write(audio_bytes)
        tmp_path = Path(tmp.name)
    try:
        return decode_audio_file_ffmpeg(tmp_path, sample_rate=sample_rate)
    finally:
        try:
            tmp_path.unlink(missing_ok=True)
        except OSError:
            pass


def compute_segment_activity(
    samples: np.ndarray,
    sample_rate: int = 16000,
    active_frame_rms: float = 0.005,
) -> tuple[float, float]:
    """Return (overall_rms, active_frame_ratio) for silence filtering."""
    if samples.size == 0:
        return 0.0, 0.0
    overall_rms = float(np.sqrt(np.mean(np.square(samples), dtype=np.float64)))
    frame_len = int(0.05 * sample_rate)  # 50 ms frames
    if samples.size < frame_len:
        return overall_rms, 1.0 if overall_rms >= active_frame_rms else 0.0
    n_frames = samples.size // frame_len
    framed = samples[: n_frames * frame_len].reshape(n_frames, frame_len)
    frame_rms = np.sqrt(np.mean(np.square(framed), axis=1, dtype=np.float64))
    active_ratio = float(np.mean(frame_rms >= active_frame_rms))
    return overall_rms, active_ratio


def find_valid_segments(
    samples: np.ndarray,
    sample_rate: int,
    segment_sec: float,
    min_rms: float = 0.008,
    min_active_ratio: float = 0.35,
    active_frame_rms: float = 0.005,
) -> list[dict[str, Any]]:
    """Scan non-overlapping windows across the audio and keep non-silent segments."""
    seg_len = int(round(segment_sec * sample_rate))
    total_len = samples.size
    if total_len < seg_len:
        return []

    valid: list[dict[str, Any]] = []
    n_windows = total_len // seg_len
    for idx in range(n_windows):
        start_sample = idx * seg_len
        end_sample = start_sample + seg_len
        chunk = samples[start_sample:end_sample]
        rms, active_ratio = compute_segment_activity(
            chunk, sample_rate=sample_rate, active_frame_rms=active_frame_rms
        )
        if rms >= min_rms and active_ratio >= min_active_ratio:
            valid.append(
                {
                    "start_sec": round(start_sample / sample_rate, 3),
                    "start_sample": start_sample,
                    "end_sample": end_sample,
                    "rms": round(rms, 6),
                    "active_ratio": round(active_ratio, 4),
                }
            )
    return valid


def pick_spread_indices(total_available: int, target_count: int) -> list[int]:
    """Select `target_count` indices evenly distributed across `[0, total_available - 1]`."""
    if target_count <= 0 or total_available <= 0:
        return []
    if target_count >= total_available:
        return list(range(total_available))
    if target_count == 1:
        return [total_available // 2]
    raw = np.linspace(0, total_available - 1, target_count)
    indices = [int(round(x)) for x in raw]
    # Ensure strictly unique indices
    deduped: list[int] = []
    seen: set[int] = set()
    for i in indices:
        cand = i
        while cand in seen and cand + 1 < total_available:
            cand += 1
        while cand in seen and cand - 1 >= 0:
            cand -= 1
        if cand not in seen:
            seen.add(cand)
            deduped.append(cand)
    return sorted(deduped)


def _build_mic_subwindows(
    clip: np.ndarray,
    sr: int,
    base_start_sec: float,
    min_rms: float,
    active_frame_rms: float,
    sub_sec: float = 6.0,
    n_sub: int = 3,
) -> list[dict[str, Any]]:
    """
    Build the full clip (weight=2.0) plus up to `n_sub` overlapping `sub_sec` windows (weight=1.0)
    to stabilize 7.5–10s microphone recordings against transient background noise.
    """
    full_rms, full_active = compute_segment_activity(clip, sample_rate=sr, active_frame_rms=active_frame_rms)
    dur_sec = clip.size / sr
    windows: list[dict[str, Any]] = [
        {
            "samples": clip,
            "start_sec": round(base_start_sec, 3),
            "duration_sec": round(dur_sec, 3),
            "rms": round(full_rms, 6),
            "active_ratio": round(full_active, 4),
            "weight": 2.0,
        }
    ]
    sub_len = int(round(sub_sec * sr))
    if clip.size < int(round(7.5 * sr)) or clip.size <= sub_len:
        return windows

    max_offset = clip.size - sub_len
    offsets = (
        [int(round(x)) for x in np.linspace(0, max_offset, n_sub)]
        if n_sub > 1
        else [max_offset // 2]
    )
    for off in offsets:
        sub = clip[off : off + sub_len]
        rms, active_ratio = compute_segment_activity(sub, sample_rate=sr, active_frame_rms=active_frame_rms)
        if rms >= min_rms * 0.5 and active_ratio >= 0.25:
            windows.append(
                {
                    "samples": sub,
                    "start_sec": round(base_start_sec + off / sr, 3),
                    "duration_sec": round(sub_len / sr, 3),
                    "rms": round(rms, 6),
                    "active_ratio": round(active_ratio, 4),
                    "weight": 1.0,
                }
            )
    return windows


def prepare_inference_windows(
    samples: np.ndarray,
    cfg: dict[str, Any],
    max_long_windows: int = 5,
) -> tuple[list[dict[str, Any]], dict[str, Any]]:
    """
    Prepare multi-window clips for inference (identical logic to Android `prepareWindows`):
    - Long audio (> segment_sec): pick up to 5 evenly spread active 10s windows (falling back to
      5s-hop overlapping 10s windows for 11–19s files) -> `multi_window_long` (score averaging).
    - Standard/mic clip (7.5s–10s): full clip (weight=2) + up to 3 overlapping 6s active sub-windows
      (weight=1) -> `multi_window_mic` (weighted L2-normalized embedding fusion).
    - Short clip (1.5s–7.5s): single full clip -> `single_window`.
    """
    audio_cfg = cfg["audio"]
    sr = int(audio_cfg["sample_rate"])
    segment_sec = float(audio_cfg["segment_sec"])
    min_rms = float(audio_cfg["min_rms"])
    min_active_ratio = float(audio_cfg["min_active_ratio"])
    active_frame_rms = float(audio_cfg["active_frame_rms"])

    duration_sec = samples.size / sr if sr > 0 else 0.0
    if duration_sec < 1.5:
        raise ValueError("المقطع الصوتي قصير جدًا (أقل من 1.5 ثانية). يرجى تسجيل أو رفع مقطع أطول.")

    seg_len = int(round(segment_sec * sr))
    if samples.size <= seg_len:
        rms, active_ratio = compute_segment_activity(samples, sample_rate=sr, active_frame_rms=active_frame_rms)
        if rms < min_rms * 0.5:
            raise ValueError("الصوت ضعيف جدًا أو عبارة عن صمت. يرجى التأكد من الميكروفون أو الملف الصوتي.")
        windows = _build_mic_subwindows(
            clip=samples,
            sr=sr,
            base_start_sec=0.0,
            min_rms=min_rms,
            active_frame_rms=active_frame_rms,
        )
        mode = "multi_window_mic" if len(windows) > 1 else "single_window"
        return windows, {
            "original_duration_sec": round(duration_sec, 3),
            "used_start_sec": 0.0,
            "used_duration_sec": round(duration_sec, 3),
            "rms": round(rms, 6),
            "active_ratio": round(active_ratio, 4),
            "window_count": len(windows),
            "window_mode": mode,
            "windows_start_sec": [w["start_sec"] for w in windows],
        }

    # Long audio (> segment_sec): find all non-overlapping active 10s windows
    valid = find_valid_segments(
        samples,
        sample_rate=sr,
        segment_sec=segment_sec,
        min_rms=min_rms,
        min_active_ratio=min_active_ratio,
        active_frame_rms=active_frame_rms,
    )

    # For medium-length uploads (e.g. 12–19s) with fewer than 2 non-overlapping windows,
    # scan overlapping 10s windows with a half-segment (5s) hop.
    if len(valid) < 2:
        hop = max(1, seg_len // 2)
        overlap_valid: list[dict[str, Any]] = []
        start_sample = 0
        while start_sample + seg_len <= samples.size:
            chunk = samples[start_sample : start_sample + seg_len]
            rms, active_ratio = compute_segment_activity(chunk, sample_rate=sr, active_frame_rms=active_frame_rms)
            if rms >= min_rms and active_ratio >= min_active_ratio:
                overlap_valid.append(
                    {
                        "start_sec": round(start_sample / sr, 3),
                        "start_sample": start_sample,
                        "end_sample": start_sample + seg_len,
                        "rms": round(rms, 6),
                        "active_ratio": round(active_ratio, 4),
                    }
                )
            start_sample += hop
        # Also consider the tail window ending exactly at the end of the clip
        tail_start = samples.size - seg_len
        if tail_start > 0 and (not overlap_valid or tail_start - overlap_valid[-1]["start_sample"] >= sr):
            chunk = samples[tail_start : tail_start + seg_len]
            rms, active_ratio = compute_segment_activity(chunk, sample_rate=sr, active_frame_rms=active_frame_rms)
            if rms >= min_rms and active_ratio >= min_active_ratio:
                overlap_valid.append(
                    {
                        "start_sec": round(tail_start / sr, 3),
                        "start_sample": tail_start,
                        "end_sample": tail_start + seg_len,
                        "rms": round(rms, 6),
                        "active_ratio": round(active_ratio, 4),
                    }
                )
        if len(overlap_valid) > len(valid):
            valid = overlap_valid

    if len(valid) >= 2:
        picked = pick_spread_indices(len(valid), min(max_long_windows, len(valid)))
        windows = []
        for idx in picked:
            seg = valid[idx]
            windows.append(
                {
                    "samples": samples[seg["start_sample"] : seg["end_sample"]],
                    "start_sec": seg["start_sec"],
                    "duration_sec": segment_sec,
                    "rms": seg["rms"],
                    "active_ratio": seg["active_ratio"],
                    "weight": 1.0,
                }
            )
        mean_rms = float(np.mean([w["rms"] for w in windows]))
        mean_active = float(np.mean([w["active_ratio"] for w in windows]))
        return windows, {
            "original_duration_sec": round(duration_sec, 3),
            "used_start_sec": windows[0]["start_sec"],
            "used_duration_sec": segment_sec,
            "rms": round(mean_rms, 6),
            "active_ratio": round(mean_active, 4),
            "window_count": len(windows),
            "window_mode": "multi_window_long",
            "windows_start_sec": [w["start_sec"] for w in windows],
        }

    if len(valid) == 1:
        chosen = valid[0]
        clip = samples[chosen["start_sample"] : chosen["end_sample"]]
        windows = _build_mic_subwindows(
            clip=clip,
            sr=sr,
            base_start_sec=chosen["start_sec"],
            min_rms=min_rms,
            active_frame_rms=active_frame_rms,
        )
        mode = "multi_window_mic" if len(windows) > 1 else "single_window"
        return windows, {
            "original_duration_sec": round(duration_sec, 3),
            "used_start_sec": chosen["start_sec"],
            "used_duration_sec": segment_sec,
            "rms": chosen["rms"],
            "active_ratio": chosen["active_ratio"],
            "window_count": len(windows),
            "window_mode": mode,
            "windows_start_sec": [w["start_sec"] for w in windows],
        }

    # Fallback: take first `segment_sec` if overall rms is audible
    clip = samples[:seg_len]
    rms, active_ratio = compute_segment_activity(clip, sample_rate=sr, active_frame_rms=active_frame_rms)
    if rms < min_rms * 0.5:
        raise ValueError("الصوت ضعيف جدًا أو عبارة عن صمت. يرجى تجربة مقطع واضح.")
    windows = _build_mic_subwindows(
        clip=clip,
        sr=sr,
        base_start_sec=0.0,
        min_rms=min_rms,
        active_frame_rms=active_frame_rms,
    )
    mode = "multi_window_mic" if len(windows) > 1 else "single_window"
    return windows, {
        "original_duration_sec": round(duration_sec, 3),
        "used_start_sec": 0.0,
        "used_duration_sec": segment_sec,
        "rms": round(rms, 6),
        "active_ratio": round(active_ratio, 4),
        "window_count": len(windows),
        "window_mode": mode,
        "windows_start_sec": [w["start_sec"] for w in windows],
    }


def prepare_inference_clip(
    samples: np.ndarray,
    cfg: dict[str, Any],
) -> tuple[np.ndarray, dict[str, Any]]:
    """
    Prepare an uploaded or microphone recording into a single active clip matching
    the training segment duration (up to `segment_sec`), rejecting near-silent audio.
    """
    audio_cfg = cfg["audio"]
    sr = int(audio_cfg["sample_rate"])
    segment_sec = float(audio_cfg["segment_sec"])
    min_rms = float(audio_cfg["min_rms"])
    active_frame_rms = float(audio_cfg["active_frame_rms"])

    duration_sec = samples.size / sr if sr > 0 else 0.0
    if duration_sec < 1.5:
        raise ValueError("المقطع الصوتي قصير جدًا (أقل من 1.5 ثانية). يرجى تسجيل أو رفع مقطع أطول.")

    seg_len = int(round(segment_sec * sr))
    if samples.size <= seg_len:
        rms, active_ratio = compute_segment_activity(samples, sample_rate=sr, active_frame_rms=active_frame_rms)
        if rms < min_rms * 0.5:
            raise ValueError("الصوت ضعيف جدًا أو عبارة عن صمت. يرجى التأكد من الميكروفون أو الملف الصوتي.")
        return samples, {
            "original_duration_sec": round(duration_sec, 3),
            "used_start_sec": 0.0,
            "used_duration_sec": round(duration_sec, 3),
            "rms": round(rms, 6),
            "active_ratio": round(active_ratio, 4),
        }

    # For recordings longer than `segment_sec`, scan windows and pick the most representative active window near the start/middle
    valid = find_valid_segments(
        samples,
        sample_rate=sr,
        segment_sec=segment_sec,
        min_rms=min_rms,
        min_active_ratio=float(audio_cfg["min_active_ratio"]),
        active_frame_rms=active_frame_rms,
    )
    if valid:
        chosen = valid[0]
        clip = samples[chosen["start_sample"] : chosen["end_sample"]]
        return clip, {
            "original_duration_sec": round(duration_sec, 3),
            "used_start_sec": chosen["start_sec"],
            "used_duration_sec": segment_sec,
            "rms": chosen["rms"],
            "active_ratio": chosen["active_ratio"],
        }

    # Fallback: take first `segment_sec` if overall rms is audible
    clip = samples[:seg_len]
    rms, active_ratio = compute_segment_activity(clip, sample_rate=sr, active_frame_rms=active_frame_rms)
    if rms < min_rms * 0.5:
        raise ValueError("الصوت ضعيف جدًا أو عبارة عن صمت. يرجى تجربة مقطع واضح.")
    return clip, {
        "original_duration_sec": round(duration_sec, 3),
        "used_start_sec": 0.0,
        "used_duration_sec": segment_sec,
        "rms": round(rms, 6),
        "active_ratio": round(active_ratio, 4),
    }


def _apply_random_eq(y: np.ndarray, sample_rate: int, rng: np.random.Generator) -> np.ndarray:
    """Apply smooth random 4-band EQ (bass/low-mid/high-mid/treble) in FFT domain to simulate different mics/studios/YouTube EQ."""
    n = y.size
    spec = np.fft.rfft(y)
    freqs = np.fft.rfftfreq(n, d=1.0 / sample_rate)
    # Control points in Hz and random gains in dB (-8 to +8 dB)
    anchor_hz = np.array([0.0, 200.0, 800.0, 2500.0, 5500.0, sample_rate / 2.0])
    gains_db = rng.uniform(-7.0, 7.0, size=anchor_hz.shape)
    gains_db[0] = rng.uniform(-10.0, 2.0)   # sub-bass rolloff common on speakers/mics
    gains_db[-1] = rng.uniform(-10.0, 2.0)  # high-freq rolloff
    interp_db = np.interp(freqs, anchor_hz, gains_db)
    gain_lin = 10.0 ** (interp_db / 20.0)
    return np.fft.irfft(spec * gain_lin, n=n)


def simulate_mic_channel(
    samples: np.ndarray,
    sample_rate: int,
    rng: np.random.Generator,
    variant: int = 0,
) -> np.ndarray:
    """
    Simulate realistic cross-source / phone-speaker + laptop-microphone acoustic channels:
    random multi-band EQ + bandpass filtering + multi-tap room reverb + ambient noise.
    Always applied strictly inside the segment's own split/surah.
    """
    y = samples.astype(np.float64, copy=True)
    nyq = sample_rate / 2.0

    # 1. Random EQ / spectral tilt (simulates different studio mics, YouTube codecs, and speakers)
    y = _apply_random_eq(y, sample_rate, rng)

    # 2. Bandpass filter (speaker/mic frequency limits)
    if variant == 0:
        low_hz = float(rng.uniform(220.0, 420.0))
        high_hz = float(rng.uniform(3000.0, 4600.0))
        snr_db = float(rng.uniform(12.0, 22.0))
    else:
        low_hz = float(rng.uniform(120.0, 280.0))
        high_hz = float(rng.uniform(4200.0, 6500.0))
        snr_db = float(rng.uniform(16.0, 28.0))

    b, a = butter(4, [low_hz / nyq, min(high_hz / nyq, 0.95)], btype="band")
    y = filtfilt(b, a, y)

    # 3. Multi-tap room reverb (2 early reflections)
    reverb = y.copy()
    for d_min, d_max, g_min, g_max in [(0.015, 0.035, 0.15, 0.32), (0.045, 0.085, 0.08, 0.20)]:
        delay = int(rng.uniform(d_min, d_max) * sample_rate)
        gain = float(rng.uniform(g_min, g_max))
        if delay < y.size:
            reverb[delay:] += y[:-delay] * gain
    y = reverb

    # 4. Additive ambient room noise
    sig_power = float(np.mean(y ** 2)) + 1e-12
    noise_power = sig_power / (10.0 ** (snr_db / 10.0))
    noise = rng.normal(0.0, np.sqrt(noise_power), size=y.shape)
    y = y + noise
    return y.astype(np.float32)


def simulate_live_hall_channel(
    samples: np.ndarray,
    sample_rate: int,
    rng: np.random.Generator,
    crop_sec: float | None = None,
) -> np.ndarray:
    """
    Simulate realistic mosque/prayer-hall reverb + YouTube/PA audio compression + colored ambient noise
    (optionally cropped to `crop_sec`, e.g. 6s, to match short mic sub-windows).
    Helps studio-trained reciters (e.g. Mishary Alafasy) generalize to live/taraweeh/YouTube/mic clips
    without falling into live-hafla reciters' SVM boundaries.
    """
    y = samples.astype(np.float64, copy=True)
    if crop_sec is not None:
        crop_len = int(round(crop_sec * sample_rate))
        if 0 < crop_len < y.size:
            max_off = y.size - crop_len
            off = int(rng.integers(0, max_off + 1))
            y = y[off : off + crop_len]

    nyq = sample_rate / 2.0

    # 1. Synthetic exponential-decay mosque / hall impulse response (RT60: 0.40s–1.15s)
    rt60 = float(rng.uniform(0.40, 1.15))
    rir_len = min(int(round(rt60 * 0.75 * sample_rate)), int(0.8 * sample_rate))
    t = np.arange(rir_len, dtype=np.float64) / sample_rate
    decay = np.exp(-6.9078 * t / max(rt60, 0.1))  # -60 dB at RT60
    tail = rng.normal(0.0, 1.0, size=rir_len) * decay
    # Low-pass the reverb tail (halls absorb high frequencies faster than mids)
    b_lp, a_lp = butter(2, min(3200.0 / nyq, 0.9), btype="low")
    tail = filtfilt(b_lp, a_lp, tail)
    tail_norm = float(np.sqrt(np.mean(tail ** 2))) + 1e-12
    tail = tail / (tail_norm * np.sqrt(rir_len))
    wet_gain = float(rng.uniform(0.28, 0.58))
    rir = np.zeros(rir_len, dtype=np.float64)
    rir[0] = 1.0
    # Add 2 distinct early reflections + diffuse mosque tail
    for d_s, g_r in [(rng.uniform(0.02, 0.05), rng.uniform(0.18, 0.35)), (rng.uniform(0.06, 0.12), rng.uniform(0.10, 0.22))]:
        idx = int(d_s * sample_rate)
        if idx < rir_len:
            rir[idx] += float(g_r)
    rir += wet_gain * tail
    y = fftconvolve(y, rir, mode="full")[: y.size]

    # 2. Random EQ + PA/YouTube bandwidth + gentle soft-clip dynamic compression
    y = _apply_random_eq(y, sample_rate, rng)
    low_hz = float(rng.uniform(110.0, 290.0))
    high_hz = float(rng.uniform(3400.0, 6200.0))
    b, a = butter(4, [low_hz / nyq, min(high_hz / nyq, 0.95)], btype="band")
    y = filtfilt(b, a, y)

    rms = float(np.sqrt(np.mean(y ** 2))) + 1e-8
    drive = float(rng.uniform(1.2, 2.2))
    y = np.tanh((y / rms) * 0.35 * drive) * rms

    # 3. Colored low-frequency ambient noise (1/f mosque AC / room hum)
    snr_db = float(rng.uniform(13.0, 24.0))
    white = rng.normal(0.0, 1.0, size=y.shape)
    spec_n = np.fft.rfft(white)
    freqs = np.fft.rfftfreq(y.size, d=1.0 / sample_rate)
    pink = np.fft.irfft(spec_n / np.sqrt(np.maximum(freqs, 40.0)), n=y.size)
    pink_rms = float(np.sqrt(np.mean(pink ** 2))) + 1e-12
    sig_rms = float(np.sqrt(np.mean(y ** 2))) + 1e-12
    noise_rms = sig_rms / (10.0 ** (snr_db / 20.0))
    y = y + pink * (noise_rms / pink_rms)
    return y.astype(np.float32)


def _compute_delta(feat: np.ndarray, width: int = 2) -> np.ndarray:
    """Compute local regression delta along time axis (axis=1), invariant to constant channel EQ shifts."""
    n_coeff, n_frames = feat.shape
    if n_frames < 2 * width + 1:
        return np.zeros_like(feat)
    padded = np.pad(feat, ((0, 0), (width, width)), mode="edge")
    denom = 2.0 * sum(w * w for w in range(1, width + 1))
    delta = np.zeros_like(feat, dtype=np.float64)
    for w in range(1, width + 1):
        delta += w * (padded[:, width + w : width + w + n_frames] - padded[:, width - w : width - w + n_frames])
    return delta / denom


def extract_mfcc_features(samples: np.ndarray, cfg: dict[str, Any]) -> np.ndarray:
    """
    Shared channel-robust MFCC feature extractor used identically in training, evaluation, file upload, and mic inference.
    Computes 20 MFCC coefficients over vocal-band frames (80-7600 Hz) + Delta & Delta-Delta coefficients,
    returning [mean(20), std(20), std(delta, 20), std(delta2, 20)] -> 80 features
    (60 of 80 features are mathematically invariant to constant microphone/speaker EQ offsets).
    """
    sr = int(cfg["audio"]["sample_rate"])
    mfcc_cfg = cfg["mfcc"]
    n_mfcc = int(mfcc_cfg["n_mfcc"])
    n_fft = int(mfcc_cfg["n_fft"])
    hop_length = int(mfcc_cfg["hop_length"])
    win_length = int(mfcc_cfg["win_length"])

    y = samples.astype(np.float64, copy=False)
    # Remove DC offset and normalize RMS loudness
    y = y - np.mean(y)
    rms = float(np.sqrt(np.mean(y ** 2))) + 1e-8
    y = y * (0.1 / rms)

    # Short-time Fourier transform (Hann window, 25ms window, 10ms hop at 16kHz)
    _, _, Zxx = stft(
        y,
        fs=sr,
        window="hann",
        nperseg=win_length,
        noverlap=win_length - hop_length,
        nfft=n_fft,
        boundary="zeros",
        padded=True,
    )
    power_spec = np.abs(Zxx) ** 2
    mel_fb = _get_mel_filterbank(sr=sr, n_fft=n_fft, n_mels=128, fmin=80.0, fmax=min(7600.0, sr / 2.0))
    mel_spec = mel_fb @ power_spec
    ref = max(float(np.max(mel_spec)), 1e-10)
    log_mel = 10.0 * np.log10(np.maximum(mel_spec, 1e-10)) - 10.0 * np.log10(ref)
    log_mel = np.maximum(log_mel, log_mel.max() - 80.0)

    # Type-II orthonormal DCT along mel axis
    mfcc = dct(log_mel, type=2, axis=0, norm="ortho")[:n_mfcc, :]

    # Frame-level deltas (cancel out constant microphone/speaker EQ shifts)
    delta1 = _compute_delta(mfcc, width=2)
    delta2 = _compute_delta(delta1, width=2)

    means = np.mean(mfcc, axis=1, dtype=np.float64)
    stds = np.std(mfcc, axis=1, dtype=np.float64)
    d1_stds = np.std(delta1, axis=1, dtype=np.float64)
    d2_stds = np.std(delta2, axis=1, dtype=np.float64)
    return np.concatenate([means, stds, d1_stds, d2_stds]).astype(np.float64)


_SPEAKER_EXTRACTOR_CACHE: dict[str, Any] = {}


def _get_speaker_extractor(model_path: str | Path, num_threads: int = 2) -> Any:
    resolved = str(Path(model_path).resolve())
    cache_key = f"{resolved}::{num_threads}"
    if cache_key in _SPEAKER_EXTRACTOR_CACHE:
        return _SPEAKER_EXTRACTOR_CACHE[cache_key]

    import sherpa_onnx

    if not Path(resolved).exists():
        raise FileNotFoundError(f"Speaker encoder ONNX model not found: {resolved}")

    ext_cfg = sherpa_onnx.SpeakerEmbeddingExtractorConfig(
        model=resolved,
        num_threads=num_threads,
        provider="cpu",
    )
    extractor = sherpa_onnx.SpeakerEmbeddingExtractor(ext_cfg)
    _SPEAKER_EXTRACTOR_CACHE[cache_key] = extractor
    return extractor


def get_speaker_encoder_paths(cfg: dict[str, Any]) -> list[Path]:
    """Return resolved speaker encoder ONNX paths (supports single or multi-encoder fusion)."""
    from .config import PROJECT_ROOT

    raw_models = cfg.get("speaker_encoder_models")
    if isinstance(raw_models, list) and raw_models:
        entries = [str(m) for m in raw_models]
    else:
        entries = [
            str(
                cfg.get(
                    "speaker_encoder_model",
                    "models/speaker_encoder/wespeaker_en_voxceleb_resnet34_LM.onnx",
                )
            )
        ]

    resolved: list[Path] = []
    for entry in entries:
        p = Path(entry)
        if not p.is_absolute():
            p = PROJECT_ROOT / p
        resolved.append(p)
    return resolved


def extract_single_speaker_embedding(
    samples: np.ndarray,
    sample_rate: int,
    model_path: str | Path,
) -> np.ndarray:
    """Extract an L2-normalized neural speaker embedding from a single ONNX encoder."""
    extractor = _get_speaker_extractor(model_path)

    y = samples.astype(np.float32, copy=False)
    y = y - float(np.mean(y))
    rms = float(np.sqrt(np.mean(y.astype(np.float64) ** 2))) + 1e-8
    y = (y * (0.1 / rms)).astype(np.float32)

    stream = extractor.create_stream()
    stream.accept_waveform(sample_rate=sample_rate, waveform=y.tolist())
    stream.input_finished()
    emb = np.asarray(extractor.compute(stream), dtype=np.float64)
    norm = float(np.linalg.norm(emb)) + 1e-12
    return emb / norm


def get_speaker_encoder_weights(cfg: dict[str, Any], n_encoders: int) -> list[float]:
    raw_weights = cfg.get("speaker_encoder_weights")
    if isinstance(raw_weights, list) and len(raw_weights) == n_encoders:
        weights = [max(0.0, float(w)) for w in raw_weights]
        total = sum(weights)
        if total > 0:
            return [w / total for w in weights]
    return [1.0 / max(n_encoders, 1)] * n_encoders


def extract_speaker_embedding(samples: np.ndarray, cfg: dict[str, Any]) -> np.ndarray:
    """
    Extract L2-normalized neural speaker embedding using one or multiple ONNX speaker encoders
    (e.g., 75% 3D-Speaker CAM++ 512-d + 25% WeSpeaker ResNet34-LM 256-d -> L2-normalized 768-d fusion).
    Each encoder embedding is L2-normalized independently and scaled by sqrt(weight) so the fused
    cosine similarity equals sum(w_i * cos_i).
    """
    sr = int(cfg["audio"]["sample_rate"])
    model_paths = get_speaker_encoder_paths(cfg)
    if len(model_paths) == 1:
        return extract_single_speaker_embedding(samples, sr, model_paths[0])

    weights = get_speaker_encoder_weights(cfg, len(model_paths))
    parts = [
        extract_single_speaker_embedding(samples, sr, mp) * np.sqrt(w)
        for mp, w in zip(model_paths, weights)
    ]
    fused = np.concatenate(parts, axis=0)
    norm = float(np.linalg.norm(fused)) + 1e-12
    return fused / norm


def extract_features(samples: np.ndarray, cfg: dict[str, Any]) -> np.ndarray:
    """
    Unified feature extractor used identically in training, evaluation, uploaded files, and mic inference.
    """
    backend = cfg.get("feature_backend", "speaker_embedding")
    if backend == "speaker_embedding":
        return extract_speaker_embedding(samples, cfg)
    return extract_mfcc_features(samples, cfg)
