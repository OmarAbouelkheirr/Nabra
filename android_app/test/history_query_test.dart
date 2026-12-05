import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:min_qari/arabic_text.dart';
import 'package:min_qari/engine/clip.dart';
import 'package:min_qari/engine/prediction.dart';
import 'package:min_qari/history/history_entry.dart';
import 'package:min_qari/history/history_view.dart';
import 'package:min_qari/user_message.dart';

void main() {
  final now = DateTime(2026, 12, 5, 18);

  RecognitionHistoryEntry entry({
    required String id,
    required String name,
    required bool known,
    required DateTime at,
    required RecognitionSource source,
  }) {
    return RecognitionHistoryEntry.capture(
      id: id,
      prediction: Prediction(
        reciterName: name,
        isKnown: known,
        rankingScore: 0.2,
        threshold: 0,
        top: [Candidate(name, 0.2)],
        originalDurationSec: 65,
        usedStartSec: 0,
        usedDurationSec: 10,
        elapsedMs: 10,
      ),
      source: source,
      recognizedAt: at,
    );
  }

  final entries = [
    entry(
      id: 'today',
      name: 'أحمد العجمي',
      known: true,
      at: DateTime(2026, 12, 5, 15),
      source: RecognitionSource.microphone,
    ),
    entry(
      id: 'yesterday',
      name: 'القارئ غير معروف',
      known: false,
      at: DateTime(2026, 12, 4, 9, 5),
      source: RecognitionSource.sharedFile,
    ),
    entry(
      id: 'older',
      name: 'محمود خليل الحصري',
      known: true,
      at: DateTime(2026, 12, 1, 0),
      source: RecognitionSource.importedFile,
    ),
    entry(
      id: 'last-year',
      name: 'محمد صديق المنشاوي',
      known: true,
      at: DateTime(2025, 12, 1, 12),
      source: RecognitionSource.microphone,
    ),
  ];

  test('search ignores Arabic diacritics and alef forms, and filters combine', () {
    final searched = applyHistoryFilter(entries, const HistoryFilter(query: 'احمَد'));
    expect(searched.map((item) => item.id), ['today']);

    final unknownShared = applyHistoryFilter(
      entries,
      const HistoryFilter(status: HistoryStatusFilter.unknown, source: RecognitionSource.sharedFile),
    );
    expect(unknownShared.map((item) => item.id), ['yesterday']);

    final recognizedMic = applyHistoryFilter(
      entries,
      const HistoryFilter(status: HistoryStatusFilter.recognized, source: RecognitionSource.microphone),
    );
    expect(recognizedMic.map((item) => item.id), ['today', 'last-year']);

    final missed = applyHistoryFilter(entries, const HistoryFilter(query: 'لا يوجد'));
    expect(missed, isEmpty);
  });

  test('groups entries into today, yesterday, and dated sections', () {
    final sections = groupHistoryEntries(entries, now);
    expect(sections.map((section) => section.title), ['اليوم', 'أمس', '1 ديسمبر', '1 ديسمبر 2025']);
    expect(sections.first.entries.single.id, 'today');
    expect(formatArabicTime(DateTime(2026, 12, 5, 15)), '3:00 م');
    expect(formatArabicTime(DateTime(2026, 12, 4, 9, 5)), '9:05 ص');
    expect(formatArabicTime(DateTime(2026, 12, 4, 0)), '12:00 ص');
    expect(formatArabicTime(DateTime(2026, 12, 1, 12)), '12:00 م');
    expect(formatHistoryWhen(DateTime(2026, 12, 4, 9, 5), now), 'أمس، 9:05 ص');
    expect(formatDurationLabel(65), '1:05');
    expect(formatDurationLabel(10), '10 ث');
    expect(historySourceLabel(RecognitionSource.sharedFile), 'ملف مشارك');
  });

  test('filenames keep a readable direction and technical errors stay hidden', () {
    expect(fileNameDirection('tilawa.mp3'), TextDirectionHint.ltr);
    expect(fileNameDirection('تلاوة.mp3'), TextDirectionHint.ltr);
    expect(fileNameDirection('تلاوة'), TextDirectionHint.rtl);
    expect(normalizeArabic('أحمَد العجمي'), 'احمد العجمي');

    expect(
      userFacingMessage(StateError('الصوت ضعيف أو عبارة عن صمت. قرّب الميكروفون أو اختَر مقطع أوضح.')),
      'الصوت ضعيف أو عبارة عن صمت. قرّب الميكروفون أو اختَر مقطع أوضح.',
    );
    expect(
      userFacingMessage(ClipRejected('المقطع قصير جدًا. سجّل أو ارفع 10 ثواني على الأقل.')),
      'المقطع قصير جدًا. سجّل أو ارفع 10 ثواني على الأقل.',
    );
    expect(
      userFacingMessage(PlatformException(code: 'no_audio', message: 'java.lang.RuntimeException: boom')),
      msgShareNoAudio,
    );
    expect(userFacingMessage(Exception('Exception: socketexception: errno')), msgGeneric);
    expect(userFacingMessage(PlatformException(code: 'inaccessible', message: '')), msgShareInaccessible);
  });
}
