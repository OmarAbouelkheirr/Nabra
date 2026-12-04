import 'dart:math' as math;
import 'dart:typed_data';

class PreparedClip {
  const PreparedClip({
    required this.samples,
    required this.originalDurationSec,
    required this.usedStartSec,
    required this.usedDurationSec,
    required this.rms,
    required this.activeRatio,
  });

  final Float32List samples;
  final double originalDurationSec;
  final double usedStartSec;
  final double usedDurationSec;
  final double rms;
  final double activeRatio;
}

class ClipRejected implements Exception {
  ClipRejected(this.message);
  final String message;

  @override
  String toString() => message;
}

class AudioWindow {
  const AudioWindow({
    required this.samples,
    required this.startSec,
    required this.durationSec,
    required this.rms,
    required this.activeRatio,
    required this.weight,
  });

  final Float32List samples;
  final double startSec;
  final double durationSec;
  final double rms;
  final double activeRatio;
  final double weight;
}

class PreparedWindows {
  const PreparedWindows({
    required this.windows,
    required this.mode,
    required this.originalDurationSec,
    required this.usedStartSec,
    required this.usedDurationSec,
    required this.rms,
    required this.activeRatio,
  });

  final List<AudioWindow> windows;
  final String mode;
  final double originalDurationSec;
  final double usedStartSec;
  final double usedDurationSec;
  final double rms;
  final double activeRatio;
}

const int sampleRate = 16000;
const int segmentSamples = 160000;
const int subWindowSamples = 96000; // 6.0s overlapping sub-windows for mic clips
const int minSubWindowClipSamples = 120000; // 7.5s minimum duration to slice sub-windows
const double minRms = 0.008;
const double minActiveRatio = 0.35;
const double activeFrameRms = 0.005;

List<int> pickSpreadIndices(int totalAvailable, int targetCount) {
  if (targetCount <= 0 || totalAvailable <= 0) {
    return const [];
  }
  if (targetCount >= totalAvailable) {
    return List<int>.generate(totalAvailable, (i) => i);
  }
  if (targetCount == 1) {
    return [totalAvailable ~/ 2];
  }
  final deduped = <int>[];
  final seen = <int>{};
  for (var idx = 0; idx < targetCount; idx++) {
    final raw = (idx * (totalAvailable - 1)) / (targetCount - 1);
    var cand = raw.round();
    while (seen.contains(cand) && cand + 1 < totalAvailable) {
      cand++;
    }
    while (seen.contains(cand) && cand - 1 >= 0) {
      cand--;
    }
    if (!seen.contains(cand)) {
      seen.add(cand);
      deduped.add(cand);
    }
  }
  deduped.sort();
  return deduped;
}

List<AudioWindow> _buildMicSubwindows(Float32List clip, double baseStartSec) {
  final fullActivity = _activity(clip);
  final windows = <AudioWindow>[
    AudioWindow(
      samples: clip,
      startSec: baseStartSec,
      durationSec: clip.length / sampleRate,
      rms: fullActivity.$1,
      activeRatio: fullActivity.$2,
      weight: 2.0,
    ),
  ];
  if (clip.length < minSubWindowClipSamples || clip.length <= subWindowSamples) {
    return windows;
  }

  final maxOffset = clip.length - subWindowSamples;
  const subCount = 3;
  for (var i = 0; i < subCount; i++) {
    final offset = ((i * maxOffset) / (subCount - 1)).round();
    final sub = clip.sublist(offset, offset + subWindowSamples);
    final activity = _activity(sub);
    if (activity.$1 >= minRms * 0.5 && activity.$2 >= 0.25) {
      windows.add(
        AudioWindow(
          samples: sub,
          startSec: baseStartSec + offset / sampleRate,
          durationSec: subWindowSamples / sampleRate,
          rms: activity.$1,
          activeRatio: activity.$2,
          weight: 1.0,
        ),
      );
    }
  }
  return windows;
}

PreparedWindows prepareWindows(Float32List samples, {int maxLongWindows = 5}) {
  final duration = samples.length / sampleRate;
  if (duration < 1.5) {
    throw ClipRejected('المقطع قصير جدًا. سجّل أو ارفع 10 ثواني على الأقل.');
  }

  if (samples.length <= segmentSamples) {
    final activity = _activity(samples);
    if (activity.$1 < minRms * 0.5) {
      throw ClipRejected('الصوت ضعيف أو عبارة عن صمت. قرّب الميكروفون أو اختَر مقطع أوضح.');
    }
    final windows = _buildMicSubwindows(samples, 0);
    return PreparedWindows(
      windows: windows,
      mode: windows.length > 1 ? 'multi_window_mic' : 'single_window',
      originalDurationSec: duration,
      usedStartSec: 0,
      usedDurationSec: duration,
      rms: activity.$1,
      activeRatio: activity.$2,
    );
  }

  // Scan all non-overlapping 10s active windows
  var valid = <(int start, double rms, double activeRatio)>[];
  final nonOverlapCount = samples.length ~/ segmentSamples;
  for (var index = 0; index < nonOverlapCount; index++) {
    final start = index * segmentSamples;
    final chunk = samples.sublist(start, start + segmentSamples);
    final activity = _activity(chunk);
    if (activity.$1 >= minRms && activity.$2 >= minActiveRatio) {
      valid.add((start, activity.$1, activity.$2));
    }
  }

  // For medium-length uploads (e.g. 12–19s) with <2 non-overlapping windows, scan with a 5s hop.
  if (valid.length < 2) {
    const hop = segmentSamples ~/ 2;
    final overlap = <(int start, double rms, double activeRatio)>[];
    for (var start = 0; start + segmentSamples <= samples.length; start += hop) {
      final chunk = samples.sublist(start, start + segmentSamples);
      final activity = _activity(chunk);
      if (activity.$1 >= minRms && activity.$2 >= minActiveRatio) {
        overlap.add((start, activity.$1, activity.$2));
      }
    }
    final tailStart = samples.length - segmentSamples;
    if (tailStart > 0 && (overlap.isEmpty || tailStart - overlap.last.$1 >= sampleRate)) {
      final chunk = samples.sublist(tailStart, tailStart + segmentSamples);
      final activity = _activity(chunk);
      if (activity.$1 >= minRms && activity.$2 >= minActiveRatio) {
        overlap.add((tailStart, activity.$1, activity.$2));
      }
    }
    if (overlap.length > valid.length) {
      valid = overlap;
    }
  }

  if (valid.length >= 2) {
    final picked = pickSpreadIndices(valid.length, math.min(maxLongWindows, valid.length));
    final windows = <AudioWindow>[];
    var sumRms = 0.0;
    var sumActive = 0.0;
    for (final idx in picked) {
      final seg = valid[idx];
      sumRms += seg.$2;
      sumActive += seg.$3;
      windows.add(
        AudioWindow(
          samples: samples.sublist(seg.$1, seg.$1 + segmentSamples),
          startSec: seg.$1 / sampleRate,
          durationSec: 10,
          rms: seg.$2,
          activeRatio: seg.$3,
          weight: 1.0,
        ),
      );
    }
    return PreparedWindows(
      windows: windows,
      mode: 'multi_window_long',
      originalDurationSec: duration,
      usedStartSec: windows.first.startSec,
      usedDurationSec: 10,
      rms: sumRms / windows.length,
      activeRatio: sumActive / windows.length,
    );
  }

  if (valid.length == 1) {
    final chosen = valid.first;
    final clip = samples.sublist(chosen.$1, chosen.$1 + segmentSamples);
    final startSec = chosen.$1 / sampleRate;
    final windows = _buildMicSubwindows(clip, startSec);
    return PreparedWindows(
      windows: windows,
      mode: windows.length > 1 ? 'multi_window_mic' : 'single_window',
      originalDurationSec: duration,
      usedStartSec: startSec,
      usedDurationSec: 10,
      rms: chosen.$2,
      activeRatio: chosen.$3,
    );
  }

  final fallback = samples.sublist(0, segmentSamples);
  final activity = _activity(fallback);
  if (activity.$1 < minRms * 0.5) {
    throw ClipRejected('الصوت ضعيف أو عبارة عن صمت. قرّب الميكروفون أو اختَر مقطع أوضح.');
  }
  final windows = _buildMicSubwindows(fallback, 0);
  return PreparedWindows(
    windows: windows,
    mode: windows.length > 1 ? 'multi_window_mic' : 'single_window',
    originalDurationSec: duration,
    usedStartSec: 0,
    usedDurationSec: 10,
    rms: activity.$1,
    activeRatio: activity.$2,
  );
}

PreparedClip prepareClip(Float32List samples) {
  final duration = samples.length / sampleRate;
  if (duration < 1.5) {
    throw ClipRejected('المقطع قصير جدًا. سجّل أو ارفع 10 ثواني على الأقل.');
  }

  if (samples.length <= segmentSamples) {
    final activity = _activity(samples);
    if (activity.$1 < minRms * 0.5) {
      throw ClipRejected('الصوت ضعيف أو عبارة عن صمت. قرّب الميكروفون أو اختَر مقطع أوضح.');
    }
    return PreparedClip(
      samples: samples,
      originalDurationSec: duration,
      usedStartSec: 0,
      usedDurationSec: duration,
      rms: activity.$1,
      activeRatio: activity.$2,
    );
  }

  final windows = samples.length ~/ segmentSamples;
  for (var index = 0; index < windows; index++) {
    final start = index * segmentSamples;
    final chunk = samples.sublist(start, start + segmentSamples);
    final activity = _activity(chunk);
    if (activity.$1 >= minRms && activity.$2 >= minActiveRatio) {
      return PreparedClip(
        samples: chunk,
        originalDurationSec: duration,
        usedStartSec: start / sampleRate,
        usedDurationSec: 10,
        rms: activity.$1,
        activeRatio: activity.$2,
      );
    }
  }

  final fallback = samples.sublist(0, segmentSamples);
  final activity = _activity(fallback);
  if (activity.$1 < minRms * 0.5) {
    throw ClipRejected('الصوت ضعيف أو عبارة عن صمت. قرّب الميكروفون أو اختَر مقطع أوضح.');
  }
  return PreparedClip(
    samples: fallback,
    originalDurationSec: duration,
    usedStartSec: 0,
    usedDurationSec: 10,
    rms: activity.$1,
    activeRatio: activity.$2,
  );
}

Float32List normalizeForEncoder(Float32List samples) {
  var mean = 0.0;
  for (final value in samples) {
    mean += value;
  }
  mean /= samples.length;
  var energy = 0.0;
  for (final value in samples) {
    final delta = value - mean;
    energy += delta * delta;
  }
  final scale = 0.1 / (math.sqrt(energy / samples.length) + 1e-8);
  final out = Float32List(samples.length);
  for (var i = 0; i < samples.length; i++) {
    out[i] = (samples[i] - mean) * scale;
  }
  return out;
}

Float32List l2Normalize(Float32List values) {
  var energy = 0.0;
  for (final value in values) {
    energy += value * value;
  }
  final scale = 1.0 / (math.sqrt(energy) + 1e-12);
  final out = Float32List(values.length);
  for (var i = 0; i < values.length; i++) {
    out[i] = values[i] * scale;
  }
  return out;
}

(double, double) _activity(Float32List samples) {
  if (samples.isEmpty) {
    return (0, 0);
  }
  var energy = 0.0;
  for (final value in samples) {
    energy += value * value;
  }
  final rms = math.sqrt(energy / samples.length);
  const frame = 800;
  if (samples.length < frame) {
    return (rms, rms >= activeFrameRms ? 1.0 : 0.0);
  }
  final frames = samples.length ~/ frame;
  var active = 0;
  for (var frameIndex = 0; frameIndex < frames; frameIndex++) {
    var frameEnergy = 0.0;
    final base = frameIndex * frame;
    for (var i = 0; i < frame; i++) {
      final value = samples[base + i];
      frameEnergy += value * value;
    }
    if (math.sqrt(frameEnergy / frame) >= activeFrameRms) {
      active++;
    }
  }
  return (rms, active / frames);
}
