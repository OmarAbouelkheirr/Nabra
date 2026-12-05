import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:min_qari/engine/prediction.dart';
import 'package:min_qari/theme.dart';
import 'package:min_qari/ui/reciters_page.dart';
import 'package:min_qari/ui/result_page.dart';

Widget _wrap(Widget child, {Brightness brightness = Brightness.dark}) {
  return MaterialApp(
    locale: const Locale('ar'),
    supportedLocales: const [Locale('ar')],
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    theme: buildAppTheme(brightness),
    home: child,
  );
}

void main() {
  testWidgets('RecitersPage renders with BackButton, Arabic search, and zero ErrorWidgets in dark mode', (tester) async {
    await tester.pumpWidget(
      _wrap(
        Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: FilledButton(
                onPressed: () {
                  Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => const RecitersPage(
                        names: ['أحمد العجمي', 'عبد الباسط عبد الصمد', 'محمد صديق المنشاوي'],
                      ),
                    ),
                  );
                },
                child: const Text('فتح'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('فتح'));
    await tester.pumpAndSettle();

    expect(find.byType(ErrorWidget), findsNothing);
    expect(find.byType(BackButton), findsOneWidget);
    expect(find.text('القرّاء المعروفون (3)'), findsOneWidget);
    expect(find.text('أحمد العجمي'), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'احمد');
    await tester.pumpAndSettle();

    expect(find.text('أحمد العجمي'), findsOneWidget);
    expect(find.text('محمد صديق المنشاوي'), findsNothing);
    expect(find.byType(ErrorWidget), findsNothing);
  });

  testWidgets('ResultPage hides closest list and technical numbers when reciter is known', (tester) async {
    const prediction = Prediction(
      reciterName: 'عبد الباسط عبد الصمد',
      isKnown: true,
      rankingScore: 0.842,
      threshold: -0.089,
      top: [
        Candidate('عبد الباسط عبد الصمد', 0.842),
        Candidate('محمد صديق المنشاوي', -0.412),
        Candidate('مصطفى إسماعيل', -0.601),
      ],
      originalDurationSec: 10.0,
      usedStartSec: 0.0,
      usedDurationSec: 10.0,
      elapsedMs: 420,
      windowCount: 4,
      windowMode: 'multi_window_mic',
    );

    await tester.pumpWidget(_wrap(const ResultPage(prediction: prediction), brightness: Brightness.dark));
    await tester.pumpAndSettle();

    expect(find.byType(ErrorWidget), findsNothing);
    expect(find.text('عبد الباسط عبد الصمد'), findsOneWidget);
    expect(find.text('أقرب ثلاثة قرّاء'), findsNothing);
    expect(find.text('محمد صديق المنشاوي'), findsNothing);
    expect(find.textContaining('0.842'), findsNothing);
    expect(find.textContaining('الهامش'), findsNothing);
  });

  testWidgets('ResultPage shows top 3 reciters without technical scores when reciter is unknown', (tester) async {
    const prediction = Prediction(
      reciterName: 'القارئ غير معروف',
      isKnown: false,
      rankingScore: -0.215,
      threshold: 0.010,
      top: [
        Candidate('عبد الباسط عبد الصمد', -0.215),
        Candidate('محمد صديق المنشاوي', -0.412),
        Candidate('مصطفى إسماعيل', -0.601),
      ],
      originalDurationSec: 10.0,
      usedStartSec: 0.0,
      usedDurationSec: 10.0,
      elapsedMs: 420,
      windowCount: 4,
      windowMode: 'multi_window_mic',
    );

    await tester.pumpWidget(_wrap(const ResultPage(prediction: prediction), brightness: Brightness.dark));
    await tester.pumpAndSettle();

    expect(find.byType(ErrorWidget), findsNothing);
    expect(find.text('القارئ غير معروف'), findsOneWidget);
    expect(find.text('أقرب ثلاثة قرّاء'), findsOneWidget);
    expect(find.text('عبد الباسط عبد الصمد'), findsOneWidget);
    expect(find.text('محمد صديق المنشاوي'), findsOneWidget);
    expect(find.text('مصطفى إسماعيل'), findsOneWidget);
    expect(find.textContaining('-0.215'), findsNothing);
    expect(find.textContaining('-0.412'), findsNothing);
    expect(find.textContaining('الهامش'), findsNothing);
  });
}
