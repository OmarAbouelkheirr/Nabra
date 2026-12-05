import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:min_qari/engine/quran/quran_dataset.dart';

void main() {
  late QuranDataset dataset;

  setUpAll(() {
    final file = File('assets/quran/quran.json');
    expect(file.existsSync(), isTrue, reason: 'Bundled assets/quran/quran.json must exist');
    dataset = QuranDataset.loadFromFileSync(file.path);
  });

  test('contains exactly 114 surahs and 6236 ayahs in canonical Hafs ordering', () {
    expect(dataset.surahCount, 114);
    expect(dataset.ayahCount, 6236);
    expect(dataset.totalTokens, greaterThan(70000));

    for (var s = 1; s <= 114; s++) {
      expect(dataset.surahName(s), isNotNull);
      expect(dataset.surahName(s)!.isNotEmpty, isTrue);
      final count = dataset.surahAyahCounts[s]!;
      expect(count, greaterThan(0));
      for (var a = 1; a <= count; a++) {
        final text = dataset.ayahText(s, a);
        expect(text, isNotNull, reason: 'Missing $s:$a');
        expect(text!.trim().isNotEmpty, isTrue, reason: 'Empty $s:$a');
      }
    }
  });

  test('handles Basmala consistently with Hafs numbering', () {
    final s1a1 = dataset.ayahText(1, 1)!;
    final s2a1 = dataset.ayahText(2, 1)!;
    final s9a1 = dataset.ayahText(9, 1)!;

    expect(s1a1, contains('بِسْمِ'));
    expect(s2a1, isNot(contains('بِسْمِ')));
    expect(s9a1, isNot(contains('بِسْمِ')));
  });

  test('resolveAyahs returns authentic ordered ayahs for valid ranges', () {
    final ayahs = dataset.resolveAyahs(1, 2, 4);
    expect(ayahs.length, 3);
    expect(ayahs.map((a) => a.number).toList(), [2, 3, 4]);
    expect(ayahs.first.text, contains('ٱلْحَمْدُ'));
  });
}
