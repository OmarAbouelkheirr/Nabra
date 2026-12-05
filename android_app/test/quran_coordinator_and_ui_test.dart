import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:min_qari/engine/prediction.dart';
import 'package:min_qari/engine/quran/quran_dataset.dart';
import 'package:min_qari/engine/quran/quran_prediction.dart';
import 'package:min_qari/engine/recognition_coordinator.dart';
import 'package:min_qari/history/history_entry.dart';
import 'package:min_qari/history/history_store.dart';
import 'package:min_qari/theme.dart';
import 'package:min_qari/ui/result_page.dart';

Prediction _knownReciter() => const Prediction(
      reciterName: 'محمد صديق المنشاوي',
      isKnown: true,
      rankingScore: 0.91,
      threshold: 0.0,
      top: [Candidate('محمد صديق المنشاوي', 0.91)],
      originalDurationSec: 10.0,
      usedStartSec: 0.0,
      usedDurationSec: 10.0,
      elapsedMs: 310,
    );

Prediction _unknownReciter() => const Prediction(
      reciterName: 'القارئ غير معروف',
      isKnown: false,
      rankingScore: -0.25,
      threshold: 0.0,
      top: [
        Candidate('عبد الباسط عبد الصمد', -0.25),
        Candidate('محمد صديق المنشاوي', -0.40),
        Candidate('علي الحذيفي', -0.55),
      ],
      originalDurationSec: 10.0,
      usedStartSec: 0.0,
      usedDurationSec: 10.0,
      elapsedMs: 310,
    );

QuranPrediction _knownQuran({bool partial = false}) => QuranPrediction(
      status: partial ? QuranRecognitionStatus.partial : QuranRecognitionStatus.recognized,
      passages: [
        QuranPassage(
          surahNumber: 1,
          surahName: 'الفاتحة',
          startAyah: 2,
          endAyah: 3,
          startsMidAyah: partial,
          endsMidAyah: false,
          canonicalAyahs: const [
            CanonicalAyah(number: 2, text: 'ٱلْحَمْدُ لِلَّهِ رَبِّ ٱلْعَٰلَمِينَ'),
            CanonicalAyah(number: 3, text: 'ٱلرَّحْمَٰنِ ٱلرَّحِيمِ'),
          ],
          score: 0.97,
        ),
      ],
      matchingScore: 0.97,
    );

Widget _wrap(Widget child, {Brightness brightness = Brightness.light, double textScale = 1.0}) {
  return MaterialApp(
    locale: const Locale('ar'),
    supportedLocales: const [Locale('ar')],
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    theme: buildAppTheme(brightness),
    home: MediaQuery(
      data: MediaQueryData(textScaler: TextScaler.linear(textScale)),
      child: child,
    ),
  );
}

void main() {
  group('RecognitionCoordinator', () {
    final samples = Float32List(16000 * 5);

    test('runs both engines sequentially and emits stages', () async {
      final stages = <CoordinatorStage>[];
      final coord = RecognitionCoordinator(
        recognizeReciter: (_) async => _knownReciter(),
        recognizeQuran: (_) async => _knownQuran(),
      );
      final res = await coord.run(samples, onStage: stages.add);
      expect(res, isNotNull);
      expect(res!.hasKnownReciter, isTrue);
      expect(res.hasQuranPassage, isTrue);
      expect(stages, [
        CoordinatorStage.recognizingReciter,
        CoordinatorStage.recognizingQuran,
        CoordinatorStage.preparingResult,
      ]);
    });

    test('preserves Quran result when reciter engine fails', () async {
      final coord = RecognitionCoordinator(
        recognizeReciter: (_) async => throw StateError('reciter failed'),
        recognizeQuran: (_) async => _knownQuran(),
      );
      final res = await coord.run(samples);
      expect(res!.reciterPrediction, isNull);
      expect(res.reciterError, isNotNull);
      expect(res.hasQuranPassage, isTrue);
    });

    test('preserves reciter result when Quran engine fails', () async {
      final coord = RecognitionCoordinator(
        recognizeReciter: (_) async => _knownReciter(),
        recognizeQuran: (_) async => throw StateError('asr failed'),
      );
      final res = await coord.run(samples);
      expect(res!.hasKnownReciter, isTrue);
      expect(res.quranPrediction!.status, QuranRecognitionStatus.processingError);
    });

    test('returns null when cancelled mid-flight', () async {
      var cancelled = false;
      final coord = RecognitionCoordinator(
        recognizeReciter: (_) async {
          cancelled = true;
          return _knownReciter();
        },
        recognizeQuran: (_) async => _knownQuran(),
      );
      final res = await coord.run(samples, isCancelled: () => cancelled);
      expect(res, isNull);
    });
  });

  group('History Quran persistence and migration', () {
    test('stores canonical Surah/Ayah references and resolves authentic text from dataset', () async {
      final tmpDir = Directory.systemTemp.createTempSync('nabra_hist_quran_');
      addTearDown(() => tmpDir.deleteSync(recursive: true));

      final store = RecognitionHistoryStore(directory: tmpDir);
      await store.record(
        prediction: _knownReciter(),
        quranPrediction: _knownQuran(),
        source: RecognitionSource.microphone,
      );

      // Reload from disk in a fresh store instance
      final reloaded = RecognitionHistoryStore(directory: tmpDir);
      await reloaded.load();
      expect(reloaded.entries.length, 1);
      final entry = reloaded.entries.first;
      expect(entry.surahNumber, 1);
      expect(entry.surahName, 'الفاتحة');
      expect(entry.startAyah, 2);
      expect(entry.endAyah, 3);
      expect(entry.recognizedText, isNull); // Authentic text not duplicated on disk

      final dataset = QuranDataset.loadFromFileSync(File('assets/quran/quran.json').path);
      final restored = entry.toQuranPrediction(dataset);
      expect(restored, isNotNull);
      expect(restored!.hasPassage, isTrue);
      expect(restored.primaryPassage!.canonicalAyahs.length, 2);
      expect(restored.primaryPassage!.canonicalAyahs.first.text, contains('ٱلْحَمْدُ'));
    });

    test('loads legacy v1 history entries without Quran fields cleanly', () {
      final legacy = RecognitionHistoryEntry.fromJson({
        'id': 'legacy-1',
        'reciterName': 'محمد صديق المنشاوي',
        'status': 'recognized',
        'recognizedAt': '2026-12-01T10:00:00.000Z',
        'source': 'microphone',
        'durationSec': 10.0,
        'candidates': [
          {'name': 'محمد صديق المنشاوي', 'score': 0.9},
        ],
      });
      expect(legacy.isKnown, isTrue);
      expect(legacy.hasQuranReference, isFalse);
      expect(legacy.toQuranPrediction(null), isNull);
    });
  });

  group('ResultPage Quran UI states', () {
    testWidgets('displays known reciter and known Quran passage in light and dark mode', (tester) async {
      for (final brightness in Brightness.values) {
        await tester.pumpWidget(
          _wrap(
            ResultPage(prediction: _knownReciter(), quranPrediction: _knownQuran()),
            brightness: brightness,
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(ErrorWidget), findsNothing);
        expect(find.text('محمد صديق المنشاوي'), findsOneWidget);
        expect(find.text('تم التعرّف على التلاوة'), findsOneWidget);
        expect(find.text('سورة الفاتحة'), findsOneWidget);
        expect(find.text('الآيات ٢–٣'), findsOneWidget);
        expect(find.text('نسخ الآيات'), findsOneWidget);
        expect(find.text('مشاركة النتيجة'), findsOneWidget);
      }
    });

    testWidgets('displays unknown reciter with known Quran passage and partial badge', (tester) async {
      await tester.pumpWidget(
        _wrap(
          ResultPage(prediction: _unknownReciter(), quranPrediction: _knownQuran(partial: true)),
          brightness: Brightness.dark,
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(ErrorWidget), findsNothing);
      expect(find.text('القارئ غير معروف'), findsOneWidget);
      expect(find.text('سورة الفاتحة'), findsOneWidget);
      expect(find.text('جزء من الآية'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('أقرب ثلاثة قرّاء'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('أقرب ثلاثة قرّاء'), findsOneWidget);
    });

    testWidgets('displays ambiguous Quran state with candidate locations', (tester) async {
      const ambiguous = QuranPrediction(
        status: QuranRecognitionStatus.ambiguous,
        alternatives: [
          QuranPassage(
            surahNumber: 55,
            surahName: 'الرحمن',
            startAyah: 13,
            endAyah: 13,
            startsMidAyah: false,
            endsMidAyah: false,
            canonicalAyahs: [],
          ),
          QuranPassage(
            surahNumber: 55,
            surahName: 'الرحمن',
            startAyah: 16,
            endAyah: 16,
            startsMidAyah: false,
            endsMidAyah: false,
            canonicalAyahs: [],
          ),
        ],
      );
      await tester.pumpWidget(
        _wrap(ResultPage(prediction: _knownReciter(), quranPrediction: ambiguous)),
      );
      await tester.pumpAndSettle();

      expect(find.text('لم نتمكن من تحديد الآية بدقة'), findsOneWidget);
      expect(find.text('سورة الرحمن · الآية ١٣'), findsOneWidget);
      expect(find.text('سورة الرحمن · الآية ١٦'), findsOneWidget);
    });

    testWidgets('displays insufficient audio and unavailable states without overflow on small screen + 1.5x text scale', (tester) async {
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        _wrap(
          ResultPage(
            prediction: _knownReciter(),
            quranPrediction: const QuranPrediction(status: QuranRecognitionStatus.insufficientAudio),
          ),
          textScale: 1.5,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(ErrorWidget), findsNothing);
      expect(find.text('المقطع قصير جدًا لتحديد الآية'), findsOneWidget);

      await tester.pumpWidget(
        _wrap(
          ResultPage(
            prediction: _knownReciter(),
            quranPrediction: const QuranPrediction(status: QuranRecognitionStatus.notRecognized),
          ),
          textScale: 1.5,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(ErrorWidget), findsNothing);
      expect(find.text('تعذّر تحديد السورة والآية'), findsOneWidget);
    });
  });
}
