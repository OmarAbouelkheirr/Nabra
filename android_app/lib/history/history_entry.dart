import '../arabic_text.dart';
import '../engine/prediction.dart';
import '../engine/quran/quran_dataset.dart';
import '../engine/quran/quran_prediction.dart';

enum RecognitionStatus { recognized, unknown }

enum RecognitionSource { microphone, importedFile, sharedFile }

class RecognitionHistoryEntry {
  RecognitionHistoryEntry({
    required this.id,
    required this.reciterName,
    required this.status,
    required this.recognizedAt,
    required this.source,
    required this.durationSec,
    required this.fileName,
    required this.candidates,
    required this.rankingScore,
    required this.threshold,
    required this.usedStartSec,
    required this.usedDurationSec,
    required this.elapsedMs,
    required this.windowCount,
    required this.windowMode,
    this.quranStatus,
    this.surahNumber,
    this.surahName,
    this.startAyah,
    this.endAyah,
    this.startsMidAyah = false,
    this.endsMidAyah = false,
    this.ayahRange,
    this.recognizedText,
    this.recordingId,
  });

  final String id;
  final String reciterName;
  final RecognitionStatus status;
  final DateTime recognizedAt;
  final RecognitionSource source;
  final double durationSec;
  final String? fileName;
  final List<Candidate> candidates;
  final double rankingScore;
  final double threshold;
  final double usedStartSec;
  final double usedDurationSec;
  final int elapsedMs;
  final int windowCount;
  final String windowMode;

  /// Canonical Quran recognition reference (authentic text is resolved from the
  /// bundled Quran dataset on display rather than duplicated per history row).
  final String? quranStatus;
  final int? surahNumber;
  final String? surahName;
  final int? startAyah;
  final int? endAyah;
  final bool startsMidAyah;
  final bool endsMidAyah;
  final String? ayahRange;
  final String? recognizedText;
  final String? recordingId;

  bool get isKnown => status == RecognitionStatus.recognized;

  bool get hasQuranReference =>
      surahNumber != null &&
      startAyah != null &&
      endAyah != null &&
      (quranStatus == QuranRecognitionStatus.recognized.name ||
          quranStatus == QuranRecognitionStatus.partial.name);

  String? get quranSummaryLabel {
    if (!hasQuranReference) return null;
    final name = surahName ?? 'سورة $surahNumber';
    final surahTitle = name.startsWith('سورة ') ? name : 'سورة $name';
    final range = ayahRange ?? formatArabicAyahRange(startAyah!, endAyah!);
    return '$surahTitle · $range';
  }

  factory RecognitionHistoryEntry.capture({
    required String id,
    required Prediction prediction,
    required RecognitionSource source,
    required DateTime recognizedAt,
    String? fileName,
    QuranPrediction? quranPrediction,
  }) {
    final primary = quranPrediction?.hasPassage == true
        ? quranPrediction!.primaryPassage
        : null;
    return RecognitionHistoryEntry(
      id: id,
      reciterName: prediction.reciterName,
      status: prediction.isKnown ? RecognitionStatus.recognized : RecognitionStatus.unknown,
      recognizedAt: recognizedAt,
      source: source,
      durationSec: prediction.originalDurationSec,
      fileName: cleanFileName(fileName),
      candidates: prediction.top.take(3).toList(growable: false),
      rankingScore: prediction.rankingScore,
      threshold: prediction.threshold,
      usedStartSec: prediction.usedStartSec,
      usedDurationSec: prediction.usedDurationSec,
      elapsedMs: prediction.elapsedMs,
      windowCount: prediction.windowCount,
      windowMode: prediction.windowMode,
      quranStatus: quranPrediction?.status.name,
      surahNumber: primary?.surahNumber,
      surahName: primary?.surahName,
      startAyah: primary?.startAyah,
      endAyah: primary?.endAyah,
      startsMidAyah: primary?.startsMidAyah ?? false,
      endsMidAyah: primary?.endsMidAyah ?? false,
      ayahRange: primary?.ayahRangeLabel,
    );
  }

  Prediction toPrediction() {
    return Prediction(
      reciterName: reciterName,
      isKnown: isKnown,
      rankingScore: rankingScore,
      threshold: threshold,
      top: candidates,
      originalDurationSec: durationSec,
      usedStartSec: usedStartSec,
      usedDurationSec: usedDurationSec,
      elapsedMs: elapsedMs,
      windowCount: windowCount,
      windowMode: windowMode,
    );
  }

  /// Resolves a [QuranPrediction] from stored canonical Surah/Ayah references
  /// using the bundled [QuranDataset] without rerunning ASR or duplicating text.
  QuranPrediction? toQuranPrediction(QuranDataset? dataset) {
    final rawStatus = quranStatus;
    if (rawStatus == null) return null;
    final parsedStatus = QuranRecognitionStatus.values.firstWhere(
      (s) => s.name == rawStatus,
      orElse: () => QuranRecognitionStatus.notRecognized,
    );
    if (!hasQuranReference) {
      return QuranPrediction(status: parsedStatus);
    }
    final sNum = surahNumber!;
    final aStart = startAyah!;
    final aEnd = endAyah!;
    final resolvedName = dataset?.surahName(sNum) ?? surahName ?? '$sNum';
    final ayahs = dataset?.resolveAyahs(sNum, aStart, aEnd) ?? const <CanonicalAyah>[];
    return QuranPrediction(
      status: parsedStatus,
      passages: [
        QuranPassage(
          surahNumber: sNum,
          surahName: resolvedName,
          startAyah: aStart,
          endAyah: aEnd,
          startsMidAyah: startsMidAyah,
          endsMidAyah: endsMidAyah,
          canonicalAyahs: ayahs,
        ),
      ],
    );
  }

  Map<String, Object?> toJson() {
    return {
      'id': id,
      'reciterName': reciterName,
      'status': status.name,
      'recognizedAt': recognizedAt.toUtc().toIso8601String(),
      'source': source.name,
      'durationSec': durationSec,
      'fileName': fileName,
      'candidates': [
        for (final candidate in candidates) {'name': candidate.name, 'score': candidate.score},
      ],
      'rankingScore': rankingScore,
      'threshold': threshold,
      'usedStartSec': usedStartSec,
      'usedDurationSec': usedDurationSec,
      'elapsedMs': elapsedMs,
      'windowCount': windowCount,
      'windowMode': windowMode,
      'quranStatus': quranStatus,
      'surahNumber': surahNumber,
      'surahName': surahName,
      'startAyah': startAyah,
      'endAyah': endAyah,
      'startsMidAyah': startsMidAyah,
      'endsMidAyah': endsMidAyah,
      'ayahRange': ayahRange,
      'recognizedText': recognizedText,
      'recordingId': recordingId,
    };
  }

  factory RecognitionHistoryEntry.fromJson(Map<dynamic, dynamic> json) {
    final id = json['id'];
    final name = json['reciterName'];
    final recognizedAt = json['recognizedAt'];
    if (id is! String || id.isEmpty || name is! String || name.isEmpty || recognizedAt is! String) {
      throw const FormatException('سجل غير صالح.');
    }
    final status = _status(json['status']);
    final source = _source(json['source']);
    if (status == null || source == null) {
      throw const FormatException('سجل غير صالح.');
    }
    final candidates = <Candidate>[];
    final rawCandidates = json['candidates'];
    if (rawCandidates is List) {
      for (final item in rawCandidates) {
        if (item is! Map) continue;
        final candidateName = item['name'];
        final score = item['score'];
        if (candidateName is String && score is num) {
          candidates.add(Candidate(candidateName, score.toDouble()));
        }
      }
    }
    return RecognitionHistoryEntry(
      id: id,
      reciterName: name,
      status: status,
      recognizedAt: DateTime.parse(recognizedAt).toLocal(),
      source: source,
      durationSec: _double(json['durationSec']),
      fileName: json['fileName'] is String ? cleanFileName(json['fileName'] as String) : null,
      candidates: candidates.take(3).toList(growable: false),
      rankingScore: _double(json['rankingScore']),
      threshold: _double(json['threshold']),
      usedStartSec: _double(json['usedStartSec']),
      usedDurationSec: _double(json['usedDurationSec']),
      elapsedMs: _int(json['elapsedMs']),
      windowCount: _int(json['windowCount'], fallback: 1),
      windowMode: json['windowMode'] is String ? json['windowMode'] as String : 'single_window',
      quranStatus: _optionalString(json['quranStatus']),
      surahNumber: _optionalInt(json['surahNumber']),
      surahName: _optionalString(json['surahName']),
      startAyah: _optionalInt(json['startAyah']),
      endAyah: _optionalInt(json['endAyah']),
      startsMidAyah: json['startsMidAyah'] == true,
      endsMidAyah: json['endsMidAyah'] == true,
      ayahRange: _optionalString(json['ayahRange']),
      recognizedText: _optionalString(json['recognizedText']),
      recordingId: _optionalString(json['recordingId']),
    );
  }
}

RecognitionStatus? _status(Object? raw) {
  if (raw == 'recognized') return RecognitionStatus.recognized;
  if (raw == 'unknown') return RecognitionStatus.unknown;
  return null;
}

RecognitionSource? _source(Object? raw) {
  for (final source in RecognitionSource.values) {
    if (source.name == raw) return source;
  }
  return null;
}

double _double(Object? raw) => raw is num ? raw.toDouble() : 0;

int _int(Object? raw, {int fallback = 0}) => raw is num ? raw.toInt() : fallback;

int? _optionalInt(Object? raw) => raw is num ? raw.toInt() : null;

String? _optionalString(Object? raw) {
  if (raw is! String) return null;
  final trimmed = raw.trim();
  return trimmed.isEmpty ? null : trimmed;
}
