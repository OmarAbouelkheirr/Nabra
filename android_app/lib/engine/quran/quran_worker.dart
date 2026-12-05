import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:sherpa_onnx/sherpa_onnx.dart';

import '../clip.dart' show sampleRate;
import 'quran_dataset.dart';
import 'quran_matcher.dart';
import 'quran_prediction.dart';

const int _maxSinglePassSamples = sampleRate * 25; // 25s
const int _longChunkSamples = sampleRate * 15; // 15s chronological chunks
const int _longChunkHopSamples = sampleRate * 13; // 2s overlap
const int _maxLongChunks = 3; // bound mobile CPU/memory for very long files
const double _minAudioSec = 1.5;
const double _minRmsForAsr = 0.004;

void quranWorker(SendPort mainSend) {
  final inbox = ReceivePort();
  mainSend.send(inbox.sendPort);

  OfflineRecognizer? recognizer;
  QuranMatcher? matcher;
  var modelVersion = 'quran-asr-small-int8';

  inbox.listen((message) {
    final reply = message[0] as SendPort;
    final command = message[1] as String;
    try {
      if (command == 'init') {
        initBindings();
        final modelPath = message[2] as String;
        final tokensPath = message[3] as String;
        final datasetPath = message[4] as String;
        modelVersion = (message[5] as String?) ?? modelVersion;

        recognizer?.free();
        recognizer = OfflineRecognizer(
          OfflineRecognizerConfig(
            model: OfflineModelConfig(
              zipformerCtc: OfflineZipformerCtcModelConfig(model: modelPath),
              tokens: tokensPath,
              numThreads: 2,
              debug: false,
              provider: 'cpu',
            ),
          ),
        );
        final dataset = QuranDataset.loadFromFileSync(datasetPath);
        matcher = QuranMatcher(dataset);

        reply.send({
          'ok': true,
          'surahCount': dataset.surahCount,
          'ayahCount': dataset.ayahCount,
        });
        return;
      }

      if (command == 'recognize') {
        final currentRec = recognizer;
        final currentMatcher = matcher;
        if (currentRec == null || currentMatcher == null) {
          throw StateError('محرك التعرّف على الآيات غير جاهز بعد.');
        }
        final bytes = (message[2] as TransferableTypedData).materialize().asUint8List();
        final aligned = Uint8List.fromList(bytes);
        final samples = aligned.buffer.asFloat32List();
        final prediction = _recognizeSamples(
          currentRec,
          currentMatcher,
          samples,
          modelVersion: modelVersion,
        );
        reply.send({'ok': true, 'prediction': prediction.toMap()});
        return;
      }

      if (command == 'dispose') {
        recognizer?.free();
        recognizer = null;
        matcher = null;
        reply.send({'ok': true});
        inbox.close();
        return;
      }

      reply.send({'ok': false, 'error': 'أمر غير معروف.'});
    } catch (error) {
      reply.send({'ok': false, 'error': error.toString()});
    }
  });
}

double _rms(Float32List samples) {
  if (samples.isEmpty) return 0.0;
  var sum = 0.0;
  for (final v in samples) {
    sum += v * v;
  }
  return math.sqrt(sum / samples.length);
}

String _transcribeChunk(OfflineRecognizer recognizer, Float32List chunk) {
  final stream = recognizer.createStream();
  try {
    stream.acceptWaveform(samples: chunk, sampleRate: sampleRate);
    recognizer.decode(stream);
    return recognizer.getResult(stream).text.replaceAll('▁', ' ').trim();
  } finally {
    stream.free();
  }
}

QuranPrediction _recognizeSamples(
  OfflineRecognizer recognizer,
  QuranMatcher matcher,
  Float32List samples, {
  required String modelVersion,
}) {
  final durationSec = samples.length / sampleRate;
  if (durationSec < _minAudioSec) {
    return QuranPrediction(
      status: QuranRecognitionStatus.insufficientAudio,
      modelVersion: modelVersion,
      failureReason: 'audio_too_short',
    );
  }

  if (samples.length <= _maxSinglePassSamples) {
    if (_rms(samples) < _minRmsForAsr) {
      return QuranPrediction(
        status: QuranRecognitionStatus.notRecognized,
        modelVersion: modelVersion,
        failureReason: 'low_energy_silence',
      );
    }
    final watch = Stopwatch()..start();
    final transcript = _transcribeChunk(recognizer, samples);
    final asrMs = watch.elapsedMilliseconds;
    return matcher.match(
      transcript,
      audioDurationSec: durationSec,
      inferenceDurationMs: asrMs,
      modelVersion: modelVersion,
    );
  }

  // Long audio (> 25s): scan chronological overlapping 15s windows starting from
  // the first active region, bounding total CPU work to _maxLongChunks chunks.
  final asrWatch = Stopwatch()..start();
  QuranPrediction? best;
  var processed = 0;

  for (var start = 0;
      start < samples.length && processed < _maxLongChunks;
      start += _longChunkHopSamples) {
    final end = math.min(samples.length, start + _longChunkSamples);
    if (end - start < sampleRate * 3) break;
    final chunk = samples.sublist(start, end);
    if (_rms(chunk) < _minRmsForAsr) continue;
    processed++;

    final transcript = _transcribeChunk(recognizer, chunk);
    final pred = matcher.match(
      transcript,
      audioDurationSec: chunk.length / sampleRate,
      inferenceDurationMs: asrWatch.elapsedMilliseconds,
      modelVersion: modelVersion,
    );

    if (best == null || pred.matchingScore > best.matchingScore) {
      best = pred;
    }
    // Early stop if we already have a strong unambiguous passage match
    if (pred.hasPassage &&
        pred.status == QuranRecognitionStatus.recognized &&
        pred.matchingScore >= 0.85) {
      return pred;
    }
  }

  return best ??
      QuranPrediction(
        status: QuranRecognitionStatus.notRecognized,
        inferenceDurationMs: asrWatch.elapsedMilliseconds,
        modelVersion: modelVersion,
        failureReason: 'no_active_speech',
      );
}
