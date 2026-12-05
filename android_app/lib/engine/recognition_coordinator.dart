import 'dart:typed_data';

import 'clip.dart' show sampleRate;
import 'prediction.dart';
import 'quran/quran_prediction.dart';
import 'unified_prediction.dart';

enum CoordinatorStage {
  recognizingReciter,
  recognizingQuran,
  preparingResult,
}

typedef ReciterRecognizerFn = Future<Prediction> Function(Float32List samples);
typedef QuranRecognizerFn = Future<QuranPrediction> Function(Float32List samples);

/// Runs speaker recognition and Quran passage recognition independently on the
/// same decoded 16 kHz mono PCM audio.
///
/// Sequential execution avoids oversubscribing CPU threads on mobile devices
/// (both engines use 2 threads inside sherpa-onnx), keeps peak RAM lower, and
/// ensures a failure in one engine never discards a valid result from the other.
class RecognitionCoordinator {
  RecognitionCoordinator({
    required this.recognizeReciter,
    required this.recognizeQuran,
  });

  final ReciterRecognizerFn recognizeReciter;
  final QuranRecognizerFn recognizeQuran;

  Future<UnifiedPrediction?> run(
    Float32List samples, {
    void Function(CoordinatorStage stage)? onStage,
    bool Function()? isCancelled,
  }) async {
    final watch = Stopwatch()..start();
    final durationSec = samples.length / sampleRate;

    Prediction? reciterPred;
    String? reciterError;
    onStage?.call(CoordinatorStage.recognizingReciter);
    try {
      reciterPred = await recognizeReciter(samples);
    } catch (error) {
      reciterError = error.toString();
    }

    if (isCancelled?.call() == true) return null;

    QuranPrediction? quranPred;
    String? quranError;
    onStage?.call(CoordinatorStage.recognizingQuran);
    try {
      quranPred = await recognizeQuran(samples);
    } catch (error) {
      quranError = error.toString();
      quranPred = QuranPrediction(
        status: QuranRecognitionStatus.processingError,
        failureReason: quranError,
      );
    }

    if (isCancelled?.call() == true) return null;

    onStage?.call(CoordinatorStage.preparingResult);
    return UnifiedPrediction(
      reciterPrediction: reciterPred,
      quranPrediction: quranPred,
      audioDurationSec: durationSec,
      createdAt: DateTime.now(),
      processingDurationMs: watch.elapsedMilliseconds,
      reciterError: reciterError,
      quranError: quranError,
    );
  }
}
