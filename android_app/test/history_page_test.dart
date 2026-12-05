import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:min_qari/engine/prediction.dart';
import 'package:min_qari/history/history_entry.dart';
import 'package:min_qari/history/history_store.dart';
import 'package:min_qari/share/share_session.dart';
import 'package:min_qari/share/shared_media.dart';
import 'package:min_qari/theme.dart';
import 'package:min_qari/ui/history_page.dart';
import 'package:min_qari/ui/share_chooser.dart';
import 'package:min_qari/ui/share_panel.dart';
import 'package:min_qari/user_message.dart';

const _now = TimeOfDay(hour: 18, minute: 0);

DateTime _clock() => DateTime(2026, 12, 5, _now.hour, _now.minute);

Widget _wrap(
  Widget child, {
  Brightness brightness = Brightness.dark,
  double textScale = 1,
}) {
  return MaterialApp(
    locale: const Locale('ar'),
    supportedLocales: const [Locale('ar')],
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    theme: buildAppTheme(brightness),
    builder: (context, content) {
      return MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
        child: content ?? const SizedBox.shrink(),
      );
    },
    home: child,
  );
}

Future<void> _waitFor(WidgetTester tester, Finder finder) async {
  for (var attempt = 0; attempt < 40; attempt++) {
    if (finder.evaluate().isNotEmpty) {
      await tester.pump(const Duration(milliseconds: 250));
      return;
    }
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
    await tester.pump();
  }
  expect(finder, findsWidgets);
}

void _useScreen(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Future<void> _unmount(WidgetTester tester, RecognitionHistoryStore store) async {
  await tester.pumpWidget(const SizedBox.shrink());
  store.dispose();
}

void main() {
  late Directory directory;

  setUp(() {
    directory = Directory.systemTemp.createTempSync('nabra-history-ui-');
  });

  tearDown(() async {
    for (var attempt = 0; attempt < 8; attempt++) {
      try {
        if (directory.existsSync()) directory.deleteSync(recursive: true);
        return;
      } on FileSystemException {
        await Future<void>.delayed(const Duration(milliseconds: 40));
      }
    }
  });

  RecognitionHistoryStore store() {
    return RecognitionHistoryStore(directory: directory, now: _clock);
  }

  Future<RecognitionHistoryStore> sample(WidgetTester tester) async {
    final history = store();
    await tester.runAsync(() async {
      await history.record(
      id: 'known',
      prediction: _prediction(
        name: 'عبد الباسط عبد الصمد',
        known: true,
        top: const [
          Candidate('عبد الباسط عبد الصمد', 0.842),
          Candidate('مصطفى إسماعيل', -0.601),
        ],
      ),
      source: RecognitionSource.microphone,
      recognizedAt: DateTime(2026, 12, 5, 15),
      attemptKey: 'known',
    );
    await history.record(
      id: 'unknown',
      prediction: _prediction(
        name: 'القارئ غير معروف',
        known: false,
        top: const [
          Candidate('محمد صديق المنشاوي', -0.215),
          Candidate('محمود خليل الحصري', -0.412),
          Candidate('أحمد العجمي', -0.601),
        ],
      ),
      source: RecognitionSource.sharedFile,
      fileName: 'tilawa.mp3',
      recognizedAt: DateTime(2026, 12, 4, 9, 5),
      attemptKey: 'unknown',
    );
    await history.record(
      id: 'older',
      prediction: _prediction(name: 'محمود خليل الحصري', known: true),
      source: RecognitionSource.importedFile,
      fileName: 'husary.wav',
      recognizedAt: DateTime(2026, 12, 1, 11, 20),
      attemptKey: 'older',
    );
    });
    return history;
  }

  testWidgets('empty history explains itself and returns to recognition', (tester) async {
    final history = store();
    var recognized = 0;
    await tester.pumpWidget(
      _wrap(HistoryPage(store: history, clock: _clock, onRecognize: () => recognized++)),
    );
    await tester.pumpAndSettle();

    expect(find.text('السجل'), findsOneWidget);
    expect(find.byKey(const Key('history-empty')), findsOneWidget);
    expect(find.text('لا توجد تلاوات في السجل بعد'), findsOneWidget);
    expect(find.text('ستظهر نتائج التعرّف على التلاوات هنا تلقائيًا.'), findsOneWidget);
    await tester.tap(find.text('التعرّف على تلاوة'));
    await tester.pump();
    expect(recognized, 1);
    expect(history.entries, isEmpty);
    await _unmount(tester, history);
  });

  testWidgets('lists attempts by day and opens a saved result without recording another', (tester) async {
    final history = await sample(tester);
    final before = history.entries.length;
    await tester.pumpWidget(_wrap(HistoryPage(store: history, clock: _clock)));
    await tester.pumpAndSettle();

    expect(find.text('اليوم'), findsOneWidget);
    expect(find.text('أمس'), findsOneWidget);
    expect(find.text('1 ديسمبر'), findsOneWidget);
    expect(tester.getTopLeft(find.text('عبد الباسط عبد الصمد')).dy, lessThan(tester.getTopLeft(find.text('القارئ غير معروف')).dy));
    expect(tester.getTopLeft(find.text('القارئ غير معروف')).dy, lessThan(tester.getTopLeft(find.text('محمود خليل الحصري')).dy));

    await tester.tap(find.text('عبد الباسط عبد الصمد'));
    await tester.pumpAndSettle();
    expect(find.text('تلاوة محفوظة'), findsOneWidget);
    expect(find.text('رجوع'), findsOneWidget);
    expect(find.textContaining('اليوم'), findsWidgets);
    expect(find.textContaining('ميكروفون'), findsOneWidget);
    expect(find.text('أقرب ثلاثة قرّاء'), findsNothing);
    expect(find.text('مصطفى إسماعيل'), findsNothing);
    expect(find.textContaining('0.842'), findsNothing);
    expect(history.entries, hasLength(before));

    await tester.tap(find.text('رجوع'));
    await tester.pumpAndSettle();
    expect(history.entries, hasLength(before));

    await tester.tap(find.text('القارئ غير معروف'));
    await tester.pumpAndSettle();
    expect(find.text('أقرب ثلاثة قرّاء'), findsOneWidget);
    expect(find.text('محمد صديق المنشاوي'), findsOneWidget);
    expect(find.text('أحمد العجمي'), findsOneWidget);
    expect(find.textContaining('ملف مشارك'), findsOneWidget);
    expect(find.text('tilawa.mp3'), findsWidgets);
    expect(find.textContaining('-0.215'), findsNothing);
    expect(history.entries, hasLength(before));
    await _unmount(tester, history);
  });

  testWidgets('search and filters narrow the list, including an empty match state', (tester) async {
    final history = await sample(tester);
    await tester.pumpWidget(_wrap(HistoryPage(store: history, clock: _clock)));
    await tester.pumpAndSettle();

    await tester.enterText(find.byKey(const Key('history-search')), 'عبد الباسِط');
    await tester.pump();
    expect(find.text('عبد الباسط عبد الصمد'), findsOneWidget);
    expect(find.text('محمود خليل الحصري'), findsNothing);

    await tester.tap(find.byTooltip('مسح البحث'));
    await tester.pump();
    await tester.tap(find.byTooltip('تصفية'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilterChip, 'غير معروف'));
    await tester.pump();
    expect(find.text('عبد الباسط عبد الصمد'), findsNothing);
    expect(find.text('القارئ غير معروف'), findsOneWidget);

    navigator(tester).pop();
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('history-search')), 'لا يوجد');
    await tester.pump();
    expect(find.byKey(const Key('history-no-matches')), findsOneWidget);
    await tester.tap(find.text('مسح البحث والتصفية'));
    await tester.pump();
    expect(find.text('عبد الباسط عبد الصمد'), findsOneWidget);
    expect(find.text('محمود خليل الحصري'), findsOneWidget);
    await _unmount(tester, history);
  });

  testWidgets('deletes one entry with undo, deletes a selection, and clears history', (tester) async {
    final history = await sample(tester);
    await tester.pumpWidget(_wrap(HistoryPage(store: history, clock: _clock)));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('history-actions-known')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('حذف'));
    await _waitFor(tester, find.text('تم حذف التلاوة من السجل'));
    expect(find.text('عبد الباسط عبد الصمد'), findsNothing);
    await tester.tap(find.widgetWithText(SnackBarAction, 'تراجع'));
    await _waitFor(tester, find.text('عبد الباسط عبد الصمد'));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('المزيد'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('تحديد'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('عبد الباسط عبد الصمد'));
    await tester.tap(find.text('محمود خليل الحصري'));
    await tester.pump();
    expect(find.text('تم تحديد 2'), findsOneWidget);
    await tester.tap(find.byTooltip('حذف المحدد'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'حذف'));
    await _waitFor(tester, find.text('تم حذف التلاوات المحددة'));
    expect(find.text('عبد الباسط عبد الصمد'), findsNothing);
    expect(find.text('محمود خليل الحصري'), findsNothing);
    expect(find.text('القارئ غير معروف'), findsOneWidget);
    await tester.tap(find.widgetWithText(SnackBarAction, 'تراجع'));
    await _waitFor(tester, find.text('عبد الباسط عبد الصمد'));
    await tester.pumpAndSettle();
    expect(find.text('عبد الباسط عبد الصمد'), findsOneWidget);

    await tester.tap(find.byTooltip('المزيد'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('مسح السجل'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'مسح السجل'));
    await _waitFor(tester, find.text('تم مسح السجل'));
    expect(find.byKey(const Key('history-empty')), findsOneWidget);
    await tester.tap(find.widgetWithText(SnackBarAction, 'تراجع'));
    await _waitFor(tester, find.text('عبد الباسط عبد الصمد'));
    await tester.pumpAndSettle();
    expect(find.text('عبد الباسط عبد الصمد'), findsOneWidget);
    expect(history.entries, hasLength(3));
    await _unmount(tester, history);
  });

  testWidgets('the system back action leaves selection before leaving the page', (tester) async {
    final history = await sample(tester);
    await tester.pumpWidget(
      _wrap(
        Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: FilledButton(
                onPressed: () {
                  Navigator.of(context).push(
                    MaterialPageRoute(builder: (_) => HistoryPage(store: history, clock: _clock)),
                  );
                },
                child: const Text('فتح السجل'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('فتح السجل'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('المزيد'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('تحديد'));
    await tester.pumpAndSettle();
    expect(find.text('تحديد'), findsWidgets);

    await navigator(tester).maybePop();
    await tester.pumpAndSettle();
    expect(find.text('السجل'), findsOneWidget);
    expect(find.text('فتح السجل'), findsNothing);

    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(find.text('فتح السجل'), findsOneWidget);
    expect(history.entries, hasLength(3));
    await _unmount(tester, history);
  });

  testWidgets('history stays readable in both themes, on a narrow screen, and with large text', (tester) async {
    final history = store();
    await tester.runAsync(() => history.record(
      id: 'long',
      prediction: _prediction(
        name: 'الشيخ عبد الرحمن بن عبد العزيز آل الشيخ السديس',
        known: true,
      ),
      source: RecognitionSource.sharedFile,
      fileName: 'WhatsApp Audio 2026-12-05 at 15.04.22.mp3',
      attemptKey: 'long',
    ));

    for (final brightness in [Brightness.dark, Brightness.light]) {
      await tester.pumpWidget(_wrap(HistoryPage(store: history, clock: _clock), brightness: brightness));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byType(ErrorWidget), findsNothing);
      expect(find.text('الشيخ عبد الرحمن بن عبد العزيز آل الشيخ السديس'), findsOneWidget);
    }

    _useScreen(tester, const Size(320, 640));
    await tester.pumpWidget(
      _wrap(HistoryPage(store: history, clock: _clock), textScale: 1.6),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byType(ErrorWidget), findsNothing);

    _useScreen(tester, const Size(1280, 800));
    await tester.pumpWidget(_wrap(HistoryPage(store: history, clock: _clock), brightness: Brightness.light));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await _unmount(tester, history);
  });

  testWidgets('shared file chooser requires an explicit selection and disables unsupported files', (tester) async {
    SharedFile? chosen;
    await tester.pumpWidget(
      _wrap(
        Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: FilledButton(
                onPressed: () async {
                  chosen = await showSharedFileChooser(context, const [
                    SharedFile(uri: 'content://media/a', mimeType: 'audio/mpeg', name: 'voice.mp3', sizeBytes: 32),
                    SharedFile(uri: 'content://media/b', mimeType: 'application/pdf', name: 'notes.pdf', sizeBytes: 32),
                  ]);
                },
                child: const Text('مشاركة'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('مشاركة'));
    await tester.pumpAndSettle();
    expect(find.text('اختر ملفًا للتعرّف'), findsOneWidget);
    expect(find.text('يمكن معالجة ملف واحد في كل مرة.'), findsOneWidget);
    expect(tester.widget<ListTile>(find.widgetWithText(ListTile, 'notes.pdf')).enabled, isFalse);
    await tester.tap(find.text('voice.mp3'));
    await tester.pumpAndSettle();
    expect(chosen?.displayName, 'voice.mp3');
  });

  testWidgets('share processing shows an indeterminate state and a readable error', (tester) async {
    final session = ShareSessionController(
      cache: (uri) async => uri,
      decode: (path) async => throw StateError('unused'),
      discard: (path) async {},
      cancelNative: () async {},
    );
    session.stage = ShareStage.extracting;
    session.fileName = 'clip.mp4';
    session.isVideo = true;

    await tester.pumpWidget(
      _wrap(
        Scaffold(
          body: ShareFlowBody(session: session, onCancel: () {}, onRetry: () {}),
        ),
      ),
    );
    await tester.pump();
    expect(find.text(msgExtractingAudio), findsOneWidget);
    expect(find.text('clip.mp4'), findsOneWidget);
    expect(find.text('إلغاء'), findsOneWidget);
    expect(tester.widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator)).value, isNull);
    expect(find.textContaining('%'), findsNothing);
    expect(tester.takeException(), isNull);

    session.stage = ShareStage.failed;
    session.errorMessage = msgShareNoAudio;
    session.canRetry = true;
    await tester.pumpWidget(
      _wrap(
        Scaffold(
          body: ShareFlowBody(session: session, onCancel: () {}, onRetry: () {}),
        ),
      ),
    );
    await tester.pump();
    expect(find.text(msgShareNoAudio), findsOneWidget);
    expect(find.text('إعادة المحاولة'), findsOneWidget);
    expect(find.text('إغلاق'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    session.dispose();
  });
}

NavigatorState navigator(WidgetTester tester) {
  return tester.state<NavigatorState>(find.byType(Navigator));
}

Prediction _prediction({
  required String name,
  required bool known,
  List<Candidate>? top,
}) {
  return Prediction(
    reciterName: name,
    isKnown: known,
    rankingScore: known ? 0.842 : -0.215,
    threshold: 0.01,
    top: top ?? [Candidate(name, known ? 0.842 : -0.215)],
    originalDurationSec: 10,
    usedStartSec: 0,
    usedDurationSec: 10,
    elapsedMs: 420,
    windowCount: 4,
    windowMode: 'multi_window_mic',
  );
}
