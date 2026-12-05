import 'dart:convert';
import 'dart:io';

import 'quran_normalizer.dart';
import 'quran_prediction.dart';

class QuranTokenEntry {
  const QuranTokenEntry({
    required this.globalIndex,
    required this.surah,
    required this.ayah,
    required this.wordIndex,
    required this.norm,
    required this.skel,
  });

  final int globalIndex;
  final int surah;
  final int ayah;
  final int wordIndex;
  final String norm;
  final String skel;
}

class QuranDataset {
  QuranDataset._({
    required this.metadata,
    required this.surahNames,
    required this.surahAyahCounts,
    required this.ayahTexts,
    required this.tokens,
    required this.ayahFirstToken,
    required this.ayahLastToken,
  });

  final Map<String, Object?> metadata;
  final Map<int, String> surahNames;
  final Map<int, int> surahAyahCounts;
  final Map<int, String> ayahTexts; // key = surah * 1000 + ayah
  final List<QuranTokenEntry> tokens;
  final Map<int, int> ayahFirstToken; // key = surah * 1000 + ayah
  final Map<int, int> ayahLastToken; // key = surah * 1000 + ayah

  static int ayahKey(int surah, int ayah) => surah * 1000 + ayah;

  int get surahCount => surahNames.length;
  int get ayahCount => ayahTexts.length;
  int get totalTokens => tokens.length;

  String? surahName(int surahNumber) => surahNames[surahNumber];

  String? ayahText(int surahNumber, int ayahNumber) =>
      ayahTexts[ayahKey(surahNumber, ayahNumber)];

  List<CanonicalAyah> resolveAyahs(int surahNumber, int startAyah, int endAyah) {
    final out = <CanonicalAyah>[];
    for (var a = startAyah; a <= endAyah; a++) {
      final text = ayahText(surahNumber, a);
      if (text != null) {
        out.add(CanonicalAyah(number: a, text: text));
      }
    }
    return out;
  }

  static QuranDataset parseJson(String rawJson) {
    final decoded = jsonDecode(rawJson);
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('Invalid Quran dataset JSON.');
    }
    final rawMeta = decoded['metadata'];
    final metadata = rawMeta is Map
        ? rawMeta.map((k, v) => MapEntry(k.toString(), v as Object?))
        : <String, Object?>{};

    final rawSurahs = decoded['surahs'];
    if (rawSurahs is! List || rawSurahs.isEmpty) {
      throw const FormatException('Quran dataset contains no surahs.');
    }

    final surahNames = <int, String>{};
    final surahAyahCounts = <int, int>{};
    final ayahTexts = <int, String>{};
    final tokens = <QuranTokenEntry>[];
    final ayahFirstToken = <int, int>{};
    final ayahLastToken = <int, int>{};

    for (final rawSurah in rawSurahs) {
      if (rawSurah is! Map) continue;
      final sId = (rawSurah['id'] as num).toInt();
      final nameAr = (rawSurah['name_ar'] as String).trim();
      final rawAyahs = rawSurah['ayahs'] as List;
      surahNames[sId] = nameAr;
      surahAyahCounts[sId] = rawAyahs.length;

      for (final rawAyah in rawAyahs) {
        if (rawAyah is! Map) continue;
        final aNum = (rawAyah['number'] as num).toInt();
        final text = (rawAyah['text'] as String).trim();
        final key = ayahKey(sId, aNum);
        ayahTexts[key] = text;

        final normWords = normalizeQuranTokens(text);
        final firstIdx = tokens.length;
        for (var wIdx = 0; wIdx < normWords.length; wIdx++) {
          final nw = normWords[wIdx];
          tokens.add(
            QuranTokenEntry(
              globalIndex: tokens.length,
              surah: sId,
              ayah: aNum,
              wordIndex: wIdx,
              norm: nw,
              skel: skeletonQuranWord(nw),
            ),
          );
        }
        ayahFirstToken[key] = firstIdx;
        ayahLastToken[key] = tokens.length - 1;
      }
    }

    return QuranDataset._(
      metadata: metadata,
      surahNames: surahNames,
      surahAyahCounts: surahAyahCounts,
      ayahTexts: ayahTexts,
      tokens: tokens,
      ayahFirstToken: ayahFirstToken,
      ayahLastToken: ayahLastToken,
    );
  }

  static QuranDataset loadFromFileSync(String path) {
    return parseJson(File(path).readAsStringSync());
  }
}
