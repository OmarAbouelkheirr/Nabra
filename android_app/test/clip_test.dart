import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:min_qari/engine/clip.dart';

void main() {
  test('rejects a clip shorter than 1.5 seconds', () {
    expect(() => prepareClip(Float32List(8000)), throwsA(isA<ClipRejected>()));
  });

  test('rejects near silence', () {
    expect(() => prepareClip(Float32List(160000)), throwsA(isA<ClipRejected>()));
  });

  test('keeps the first active 10 second window', () {
    final samples = Float32List(160000 * 3);
    for (var i = 160000; i < 320000; i++) {
      samples[i] = 0.2 * math.sin(2 * math.pi * 220 * i / sampleRate);
    }
    final clip = prepareClip(samples);
    expect(clip.samples.length, segmentSamples);
    expect(clip.usedStartSec, 10);
  });

  test('prepareWindows creates full clip + 3 overlapping 6s windows for 10s mic clip', () {
    final samples = Float32List(segmentSamples);
    for (var i = 0; i < samples.length; i++) {
      samples[i] = 0.2 * math.sin(2 * math.pi * 220 * i / sampleRate);
    }
    final prepared = prepareWindows(samples);
    expect(prepared.mode, 'multi_window_mic');
    expect(prepared.windows.length, 4);
    expect(prepared.windows.first.weight, 2.0);
    expect(prepared.windows.first.durationSec, 10.0);
    expect(prepared.windows[1].startSec, closeTo(0.0, 0.01));
    expect(prepared.windows[2].startSec, closeTo(2.0, 0.01));
    expect(prepared.windows[3].startSec, closeTo(4.0, 0.01));
    expect(prepared.windows[1].durationSec, 6.0);
  });

  test('prepareWindows keeps single window for short 5s clip', () {
    final samples = Float32List(sampleRate * 5);
    for (var i = 0; i < samples.length; i++) {
      samples[i] = 0.2 * math.sin(2 * math.pi * 220 * i / sampleRate);
    }
    final prepared = prepareWindows(samples);
    expect(prepared.mode, 'single_window');
    expect(prepared.windows.length, 1);
  });

  test('prepareWindows uses overlapping 10s windows for 15s audio', () {
    final samples = Float32List(sampleRate * 15);
    for (var i = 0; i < samples.length; i++) {
      samples[i] = 0.2 * math.sin(2 * math.pi * 220 * i / sampleRate);
    }
    final prepared = prepareWindows(samples);
    expect(prepared.mode, 'multi_window_long');
    expect(prepared.windows.length, 2);
    expect(prepared.windows[0].startSec, 0.0);
    expect(prepared.windows[1].startSec, 5.0);
  });

  test('prepareWindows picks up to 5 evenly spread 10s windows for long audio', () {
    final samples = Float32List(segmentSamples * 10); // 100s
    for (var i = 0; i < samples.length; i++) {
      samples[i] = 0.2 * math.sin(2 * math.pi * 220 * i / sampleRate);
    }
    final prepared = prepareWindows(samples);
    expect(prepared.mode, 'multi_window_long');
    expect(prepared.windows.length, 5);
    expect(prepared.windows.first.startSec, 0.0);
    expect(prepared.windows.last.startSec, 90.0);
  });
}
