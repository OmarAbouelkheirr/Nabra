import '../arabic_text.dart';
import '../engine/prediction.dart';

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
    this.surahName,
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

  /// Reserved for a future surah label. Not populated by the current recognizer.
  final String? surahName;

  /// Reserved for a future ayah number or range. Not populated yet.
  final String? ayahRange;

  /// Reserved for a future transcript of the recognized recitation.
  final String? recognizedText;

  /// Reserved for identifying the original recording without storing the file.
  final String? recordingId;

  bool get isKnown => status == RecognitionStatus.recognized;

  factory RecognitionHistoryEntry.capture({
    required String id,
    required Prediction prediction,
    required RecognitionSource source,
    required DateTime recognizedAt,
    String? fileName,
  }) {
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
      'surahName': surahName,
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
      surahName: _optionalString(json['surahName']),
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

String? _optionalString(Object? raw) {
  if (raw is! String) return null;
  final trimmed = raw.trim();
  return trimmed.isEmpty ? null : trimmed;
}
