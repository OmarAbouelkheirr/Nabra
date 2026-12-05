import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:min_qari/engine/quran/quran_dataset.dart';
import 'package:min_qari/engine/quran/quran_matcher.dart';
import 'package:min_qari/engine/quran/quran_prediction.dart';

void main() {
  late QuranMatcher matcher;

  setUpAll(() {
    final dataset = QuranDataset.loadFromFileSync(File('assets/quran/quran.json').path);
    matcher = QuranMatcher(dataset);
  });

  test('matches exact single ayah with authentic text', () {
    final res = matcher.match('قل هو الله احد');
    expect(res.status, QuranRecognitionStatus.recognized);
    expect(res.primaryPassage, isNotNull);
    expect(res.primaryPassage!.surahNumber, 112);
    expect(res.primaryPassage!.surahName, 'الإخلاص');
    expect(res.primaryPassage!.startAyah, 1);
    expect(res.primaryPassage!.endAyah, 1);
    expect(res.primaryPassage!.canonicalAyahs.first.text, contains('أَحَدٌ'));
  });

  test('matches multiple consecutive ayahs', () {
    final res = matcher.match('الحمد لله رب العلمين الرحمن الرحيم ملك يوم الدين');
    expect(res.status, QuranRecognitionStatus.recognized);
    expect(res.primaryPassage!.surahNumber, 1);
    expect(res.primaryPassage!.startAyah, 2);
    expect(res.primaryPassage!.endAyah, 4);
    expect(res.primaryPassage!.canonicalAyahs.length, 3);
  });

  test('detects partial mid-ayah start and end', () {
    final res = matcher.match('لا تاخذه سنه ولا نوم له ما في السموت وما في الارض من ذا الذي يشفع عنده');
    expect(res.status, QuranRecognitionStatus.partial);
    expect(res.primaryPassage!.surahNumber, 2);
    expect(res.primaryPassage!.startAyah, 255);
    expect(res.primaryPassage!.startsMidAyah, isTrue);
    expect(res.primaryPassage!.endsMidAyah, isTrue);
  });

  test('tolerates missing, inserted, and substituted ASR words', () {
    // Missing 'من', typo 'ربهم' -> 'ربه', inserted noise word at start
    final res = matcher.match('اسذ اذ نادي ربه نداء خفيا');
    expect(res.hasPassage, isTrue);
    expect(res.primaryPassage!.surahNumber, 19);
    expect(res.primaryPassage!.startAyah, 3);
  });

  test('handles Mujawwad repeated phrases without losing alignment', () {
    final res = matcher.match(
      'اذ نادي ربه نداء خفيا اذ نادي ربه نداء خفيا قال رب اني وهن العظم مني',
    );
    expect(res.hasPassage, isTrue);
    expect(res.primaryPassage!.surahNumber, 19);
    expect(res.primaryPassage!.startAyah, 3);
    expect(res.primaryPassage!.endAyah, 4);
  });

  test('strips Istiadha and introductory Basmala for Surah 2..114', () {
    final res = matcher.match(
      'اعوذ بالله من الشيطن الرجيم بسم الله الرحمن الرحيم قل هو الله احد الله الصمد',
    );
    expect(res.status, QuranRecognitionStatus.recognized);
    expect(res.primaryPassage!.surahNumber, 112);
    expect(res.primaryPassage!.startAyah, 1);
    expect(res.primaryPassage!.endAyah, 2);
  });

  test('preserves Basmala for Al-Fatihah 1:1..3', () {
    final res = matcher.match(
      'بسم الله الرحمن الرحيم الحمد لله رب العلمين الرحمن الرحيم',
    );
    expect(res.status, QuranRecognitionStatus.recognized);
    expect(res.primaryPassage!.surahNumber, 1);
    expect(res.primaryPassage!.startAyah, 1);
    expect(res.primaryPassage!.endAyah, 3);
  });

  test('marks repeated Quranic phrases as ambiguous with alternatives', () {
    final res = matcher.match('فباي الاء ربكما تكذبان');
    expect(res.status, QuranRecognitionStatus.ambiguous);
    expect(res.alternatives.length, greaterThanOrEqualTo(2));
  });

  test('splits cross-Surah transitions into separate passages', () {
    final res = matcher.match('لم يلد ولم يولد ولم يكن له كفوا احد قل اعوذ برب الفلق من شر ما خلق');
    expect(res.hasPassage, isTrue);
    expect(res.passages.length, 2);
    expect(res.passages[0].surahNumber, 112);
    expect(res.passages[1].surahNumber, 113);
  });

  test('rejects empty transcript, insufficient audio, and unrelated Arabic speech', () {
    final emptyShort = matcher.match('', audioDurationSec: 1.0);
    expect(emptyShort.status, QuranRecognitionStatus.insufficientAudio);

    final emptyLong = matcher.match('', audioDurationSec: 8.0);
    expect(emptyLong.status, QuranRecognitionStatus.notRecognized);

    final unrelated = matcher.match('مرحبا بكم في نشرة الاخبار المسائية الطقس اليوم معتدل في القاهرة');
    expect(unrelated.status, QuranRecognitionStatus.notRecognized);
  });
}
