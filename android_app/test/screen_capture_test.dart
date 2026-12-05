import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:min_qari/engine/prediction.dart';
import 'package:min_qari/history/history_entry.dart';
import 'package:min_qari/history/history_store.dart';
import 'package:min_qari/share/share_session.dart';
import 'package:min_qari/theme.dart';
import 'package:min_qari/ui/history_page.dart';
import 'package:min_qari/ui/share_panel.dart';
import 'package:min_qari/user_message.dart';

void main() {
  testWidgets('capture history and share screens', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final directory = Directory.systemTemp.createTempSync('nabra-shots-');
    addTearDown(() {
      if (directory.existsSync()) directory.deleteSync(recursive: true);
    });
    final store = RecognitionHistoryStore(directory: directory, now: () => DateTime(2026, 12, 5, 18));
    addTearDown(store.dispose);

    Future<void> show(
      Widget child, {
      required String name,
      Brightness brightness = Brightness.dark,
      bool settle = true,
    }) async {
      await tester.pumpWidget(_frame(child, name: name, brightness: brightness));
      if (settle) {
        await tester.pumpAndSettle();
      } else {
        await tester.pump(const Duration(milliseconds: 300));
      }
    }

    await show(HistoryPage(store: store, clock: () => DateTime(2026, 12, 5, 18)), name: 'empty-dark');
    await _save(tester, 'history-empty-dark');
    await show(
      HistoryPage(store: store, clock: () => DateTime(2026, 12, 5, 18)),
      name: 'empty-light',
      brightness: Brightness.light,
    );
    await _save(tester, 'history-empty-light');

    await tester.runAsync(() async {
      await store.record(
        id: 'known',
        prediction: _prediction(name: 'عبد الباسط عبد الصمد', known: true),
        source: RecognitionSource.microphone,
        recognizedAt: DateTime(2026, 12, 5, 15),
        attemptKey: 'known',
      );
      await store.record(
        id: 'unknown',
        prediction: _prediction(
          name: 'القارئ غير معروف',
          known: false,
          top: const [
            Candidate('محمد صديق المنشاوي', -0.2),
            Candidate('محمود خليل الحصري', -0.4),
            Candidate('أحمد العجمي', -0.6),
          ],
        ),
        source: RecognitionSource.sharedFile,
        fileName: 'tilawa.mp3',
        recognizedAt: DateTime(2026, 12, 4, 9, 5),
        attemptKey: 'unknown',
      );
      await store.record(
        id: 'older',
        prediction: _prediction(
          name: 'الشيخ عبد الرحمن بن عبد العزيز آل الشيخ السديس',
          known: true,
        ),
        source: RecognitionSource.importedFile,
        fileName: 'WhatsApp Audio 2026-12-05.mp3',
        recognizedAt: DateTime(2026, 12, 1, 11, 20),
        attemptKey: 'older',
      );
    });

    await show(HistoryPage(store: store, clock: () => DateTime(2026, 12, 5, 18)), name: 'list-dark');
    await _save(tester, 'history-list-dark');
    await show(
      HistoryPage(store: store, clock: () => DateTime(2026, 12, 5, 18)),
      name: 'list-light',
      brightness: Brightness.light,
    );
    await _save(tester, 'history-list-light');

    await tester.tap(find.byTooltip('تصفية'));
    await tester.pumpAndSettle();
    await _save(tester, 'history-filters-light');
    navigator(tester).pop();
    await tester.pumpAndSettle();

    await show(HistoryPage(store: store, clock: () => DateTime(2026, 12, 5, 18)), name: 'result-dark');
    await tester.tap(find.text('القارئ غير معروف'));
    await tester.pumpAndSettle();
    await _save(tester, 'history-result-unknown-dark');

    final session = ShareSessionController(
      cache: (uri) async => uri,
      decode: (path) async => throw StateError('unused'),
      discard: (path) async {},
      cancelNative: () async {},
    );
    addTearDown(session.dispose);
    session.stage = ShareStage.recognizing;
    session.fileName = 'tilawa.mp4';
    session.isVideo = true;
    await show(
      Scaffold(body: ShareFlowBody(session: session, onCancel: () {}, onRetry: () {})),
      name: 'share-processing',
      settle: false,
    );
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 250)));
    await tester.pump();
    await _save(tester, 'share-processing-dark');

    session.stage = ShareStage.failed;
    session.errorMessage = msgShareNoAudio;
    session.canRetry = true;
    await show(
      Scaffold(body: ShareFlowBody(session: session, onCancel: () {}, onRetry: () {})),
      name: 'share-error',
      settle: false,
    );
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 250)));
    await tester.pump();
    await _save(tester, 'share-error-dark');
  });
}

Widget _frame(Widget child, {required String name, Brightness brightness = Brightness.dark}) {
  return RepaintBoundary(
    key: const Key('shot'),
    child: MaterialApp(
      key: ValueKey(name),
      debugShowCheckedModeBanner: false,
      locale: const Locale('ar'),
      supportedLocales: const [Locale('ar')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      theme: buildAppTheme(brightness),
      home: child,
    ),
  );
}

Future<void> _save(WidgetTester tester, String name) async {
  final boundary = tester.renderObject(find.byKey(const Key('shot'))) as RenderRepaintBoundary;
  final image = await tester.runAsync(() => boundary.toImage(pixelRatio: 2));
  final bytes = await tester.runAsync(() => image!.toByteData(format: ui.ImageByteFormat.png));
  final file = File('screenshots/$name.png');
  file.parent.createSync(recursive: true);
  file.writeAsBytesSync(bytes!.buffer.asUint8List());
}

NavigatorState navigator(WidgetTester tester) => tester.state<NavigatorState>(find.byType(Navigator));

Prediction _prediction({
  required String name,
  required bool known,
  List<Candidate>? top,
}) {
  return Prediction(
    reciterName: name,
    isKnown: known,
    rankingScore: known ? 0.8 : -0.2,
    threshold: 0,
    top: top ?? [Candidate(name, 0.8)],
    originalDurationSec: 12,
    usedStartSec: 0,
    usedDurationSec: 10,
    elapsedMs: 300,
    windowCount: 2,
    windowMode: 'single_window',
  );
}
