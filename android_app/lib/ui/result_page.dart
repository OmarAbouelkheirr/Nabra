import 'package:material_ui/material_ui.dart';

import '../engine/prediction.dart';

class ResultPage extends StatelessWidget {
  const ResultPage({super.key, required this.prediction});

  final Prediction prediction;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final known = prediction.isKnown;
    final headline = known ? prediction.reciterName : prediction.reciterName;
    final start = prediction.usedStartSec;
    final String window;
    if (prediction.windowMode == 'multi_window_long' && prediction.windowCount > 1) {
      window = 'اتحللت ${prediction.windowCount} نوافذ (10 ثواني لكل نافذة) موزعة على المقطع.';
    } else if (prediction.windowMode == 'multi_window_mic' && prediction.windowCount > 1) {
      window = 'اتحللت ${prediction.usedDurationSec.toStringAsFixed(0)} ثواني بدمج ${prediction.windowCount} بصمات متداخلة.';
    } else {
      window = start <= 0.05
          ? 'اتحللت أول ${prediction.usedDurationSec.toStringAsFixed(0)} ثواني.'
          : 'اتحللت ${prediction.usedDurationSec.toStringAsFixed(0)} ثواني ابتداءً من الثانية ${start.toStringAsFixed(1)}.';
    }

    return Scaffold(
      appBar: AppBar(title: const Text('النتيجة')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(24, 12, 24, 24),
          children: [
            Text(
              known ? 'القارئ' : 'خارج القرّاء المعروفين',
              style: text.titleMedium?.copyWith(color: scheme.onSurfaceVariant),
            ),
            const SizedBox(height: 8),
            Text(headline, style: text.displaySmall?.copyWith(fontWeight: FontWeight.w700, height: 1.25)),
            const SizedBox(height: 12),
            Text(
              known
                  ? 'الهامش ${prediction.rankingScore.toStringAsFixed(3)}، أعلى من حد القبول ${prediction.threshold.toStringAsFixed(3)}.'
                  : 'أقرب هامش ${prediction.rankingScore.toStringAsFixed(3)}، وأقل من حد القبول ${prediction.threshold.toStringAsFixed(3)}.',
              style: text.bodyLarge?.copyWith(color: scheme.onSurfaceVariant, height: 1.5),
            ),
            const SizedBox(height: 8),
            Text(window, style: text.bodyMedium?.copyWith(color: scheme.onSurfaceVariant)),
            const SizedBox(height: 28),
            Text('أقرب ثلاثة', style: text.titleMedium),
            const SizedBox(height: 4),
            for (var i = 0; i < prediction.top.length; i++)
              ListTile(
                contentPadding: EdgeInsets.zero,
                minVerticalPadding: 12,
                leading: CircleAvatar(
                  backgroundColor: i == 0 ? scheme.primaryContainer : scheme.surfaceContainerHighest,
                  foregroundColor: i == 0 ? scheme.onPrimaryContainer : scheme.onSurfaceVariant,
                  child: Text('${i + 1}'),
                ),
                title: Text(prediction.top[i].name, style: text.titleMedium),
                trailing: Text(
                  prediction.top[i].score.toStringAsFixed(3),
                  style: text.titleMedium?.copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
                ),
              ),
            const SizedBox(height: 28),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('محاولة جديدة'),
            ),
          ],
        ),
      ),
    );
  }
}
