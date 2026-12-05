import 'prediction.dart';
import 'quran/quran_prediction.dart';

class UnifiedPrediction {
  const UnifiedPrediction({
    this.reciterPrediction,
    this.quranPrediction,
    required this.audioDurationSec,
    required this.createdAt,
    required this.processingDurationMs,
    this.reciterError,
    this.quranError,
  });

  final Prediction? reciterPrediction;
  final QuranPrediction? quranPrediction;
  final double audioDurationSec;
  final DateTime createdAt;
  final int processingDurationMs;
  final String? reciterError;
  final String? quranError;

  bool get hasReciter => reciterPrediction != null;
  bool get hasKnownReciter => reciterPrediction?.isKnown ?? false;
  bool get hasQuranPassage => quranPrediction?.hasPassage ?? false;
}
