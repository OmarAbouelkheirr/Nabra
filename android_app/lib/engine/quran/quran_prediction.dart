enum QuranRecognitionStatus {
  recognized,
  partial,
  ambiguous,
  notRecognized,
  insufficientAudio,
  processingError,
}

class CanonicalAyah {
  const CanonicalAyah({required this.number, required this.text});

  final int number;
  final String text;

  Map<String, Object?> toMap() => {'number': number, 'text': text};

  factory CanonicalAyah.fromMap(Map<dynamic, dynamic> raw) {
    return CanonicalAyah(
      number: (raw['number'] as num).toInt(),
      text: raw['text'] as String,
    );
  }
}

class QuranPassage {
  const QuranPassage({
    required this.surahNumber,
    required this.surahName,
    required this.startAyah,
    required this.endAyah,
    required this.startsMidAyah,
    required this.endsMidAyah,
    required this.canonicalAyahs,
    this.score = 0.0,
    this.detectedAudioStartMs,
    this.detectedAudioEndMs,
  });

  final int surahNumber;
  final String surahName;
  final int startAyah;
  final int endAyah;
  final bool startsMidAyah;
  final bool endsMidAyah;
  final List<CanonicalAyah> canonicalAyahs;
  final double score;
  final int? detectedAudioStartMs;
  final int? detectedAudioEndMs;

  bool get isPartial => startsMidAyah || endsMidAyah;
  bool get isSingleAyah => startAyah == endAyah;

  String get surahTitle => 'سورة $surahName';

  String get ayahRangeLabel => formatArabicAyahRange(startAyah, endAyah);

  String get formattedCanonicalText {
    if (canonicalAyahs.isEmpty) return '';
    if (canonicalAyahs.length == 1) {
      return '${canonicalAyahs.first.text} ﴿${toArabicDigits(canonicalAyahs.first.number)}﴾';
    }
    return canonicalAyahs
        .map((a) => '${a.text} ﴿${toArabicDigits(a.number)}﴾')
        .join(' ');
  }

  Map<String, Object?> toMap() => {
    'surahNumber': surahNumber,
    'surahName': surahName,
    'startAyah': startAyah,
    'endAyah': endAyah,
    'startsMidAyah': startsMidAyah,
    'endsMidAyah': endsMidAyah,
    'canonicalAyahs': [for (final a in canonicalAyahs) a.toMap()],
    'score': score,
    if (detectedAudioStartMs != null) 'detectedAudioStartMs': detectedAudioStartMs,
    if (detectedAudioEndMs != null) 'detectedAudioEndMs': detectedAudioEndMs,
  };

  factory QuranPassage.fromMap(Map<dynamic, dynamic> raw) {
    final rawAyahs = raw['canonicalAyahs'] as List? ?? const [];
    return QuranPassage(
      surahNumber: (raw['surahNumber'] as num).toInt(),
      surahName: raw['surahName'] as String,
      startAyah: (raw['startAyah'] as num).toInt(),
      endAyah: (raw['endAyah'] as num).toInt(),
      startsMidAyah: raw['startsMidAyah'] as bool? ?? false,
      endsMidAyah: raw['endsMidAyah'] as bool? ?? false,
      canonicalAyahs: [
        for (final item in rawAyahs)
          if (item is Map) CanonicalAyah.fromMap(item),
      ],
      score: (raw['score'] as num?)?.toDouble() ?? 0.0,
      detectedAudioStartMs: (raw['detectedAudioStartMs'] as num?)?.toInt(),
      detectedAudioEndMs: (raw['detectedAudioEndMs'] as num?)?.toInt(),
    );
  }
}

class QuranPrediction {
  const QuranPrediction({
    required this.status,
    this.passages = const [],
    this.alternatives = const [],
    this.matchingScore = 0.0,
    this.inferenceDurationMs = 0,
    this.matchingDurationMs = 0,
    this.modelVersion = '',
    this.failureReason,
  });

  final QuranRecognitionStatus status;
  final List<QuranPassage> passages;
  final List<QuranPassage> alternatives;
  final double matchingScore;
  final int inferenceDurationMs;
  final int matchingDurationMs;
  final String modelVersion;
  final String? failureReason;

  bool get hasPassage =>
      (status == QuranRecognitionStatus.recognized ||
          status == QuranRecognitionStatus.partial) &&
      passages.isNotEmpty;

  QuranPassage? get primaryPassage => passages.isNotEmpty ? passages.first : null;

  Map<String, Object?> toMap() => {
    'status': status.name,
    'passages': [for (final p in passages) p.toMap()],
    'alternatives': [for (final a in alternatives) a.toMap()],
    'matchingScore': matchingScore,
    'inferenceDurationMs': inferenceDurationMs,
    'matchingDurationMs': matchingDurationMs,
    'modelVersion': modelVersion,
    'failureReason': failureReason,
  };

  factory QuranPrediction.fromMap(Map<dynamic, dynamic> raw) {
    final statusName = raw['status'] as String? ?? 'notRecognized';
    final status = QuranRecognitionStatus.values.firstWhere(
      (s) => s.name == statusName,
      orElse: () => QuranRecognitionStatus.notRecognized,
    );
    final rawPassages = raw['passages'] as List? ?? const [];
    final rawAlternatives = raw['alternatives'] as List? ?? const [];
    return QuranPrediction(
      status: status,
      passages: [
        for (final item in rawPassages)
          if (item is Map) QuranPassage.fromMap(item),
      ],
      alternatives: [
        for (final item in rawAlternatives)
          if (item is Map) QuranPassage.fromMap(item),
      ],
      matchingScore: (raw['matchingScore'] as num?)?.toDouble() ?? 0.0,
      inferenceDurationMs: (raw['inferenceDurationMs'] as num?)?.toInt() ?? 0,
      matchingDurationMs: (raw['matchingDurationMs'] as num?)?.toInt() ?? 0,
      modelVersion: raw['modelVersion'] as String? ?? '',
      failureReason: raw['failureReason'] as String?,
    );
  }
}

const _arabicDigits = ['٠', '١', '٢', '٣', '٤', '٥', '٦', '٧', '٨', '٩'];

String toArabicDigits(int value) {
  final s = value.toString();
  final buf = StringBuffer();
  for (var i = 0; i < s.length; i++) {
    final code = s.codeUnitAt(i);
    if (code >= 48 && code <= 57) {
      buf.write(_arabicDigits[code - 48]);
    } else {
      buf.writeCharCode(code);
    }
  }
  return buf.toString();
}

String formatArabicAyahRange(int startAyah, int endAyah) {
  if (startAyah == endAyah) {
    return 'الآية ${toArabicDigits(startAyah)}';
  }
  return 'الآيات ${toArabicDigits(startAyah)}–${toArabicDigits(endAyah)}';
}
