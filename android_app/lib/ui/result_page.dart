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
    final start = prediction.usedStartSec;

    final String windowSummary;
    if (prediction.windowMode == 'multi_window_long' && prediction.windowCount > 1) {
      windowSummary = 'اتحللت ${prediction.windowCount} نوافذ (10 ثواني لكل نافذة) موزعة على المقطع';
    } else if (prediction.windowMode == 'multi_window_mic' && prediction.windowCount > 1) {
      windowSummary =
          'اتحللت ${prediction.usedDurationSec.toStringAsFixed(0)} ثواني بدمج ${prediction.windowCount} بصمات متداخلة';
    } else {
      windowSummary = start <= 0.05
          ? 'اتحللت أول ${prediction.usedDurationSec.toStringAsFixed(0)} ثواني من المقطع'
          : 'اتحللت ${prediction.usedDurationSec.toStringAsFixed(0)} ثواني ابتداءً من الثانية ${start.toStringAsFixed(1)}';
    }

    final heroBg = known
        ? scheme.primaryContainer.withValues(alpha: 0.55)
        : scheme.errorContainer.withValues(alpha: 0.45);
    final heroBorder = known
        ? scheme.primary.withValues(alpha: 0.3)
        : scheme.error.withValues(alpha: 0.3);
    final heroAccent = known ? scheme.primary : scheme.error;

    return Scaffold(
      appBar: AppBar(title: const Text('نتيجة التعرّف')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
          children: [
            Container(
              padding: const EdgeInsets.all(22),
              decoration: BoxDecoration(
                color: heroBg,
                borderRadius: BorderRadius.circular(24),
                border: Border.all(color: heroBorder),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                        decoration: BoxDecoration(
                          color: heroAccent.withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              known ? Icons.verified_rounded : Icons.help_outline_rounded,
                              size: 16,
                              color: heroAccent,
                            ),
                            const SizedBox(width: 6),
                            Text(
                              known ? 'تم التعرّف على القارئ' : 'خارج القرّاء المعروفين',
                              style: text.labelLarge?.copyWith(
                                color: heroAccent,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  Text(
                    prediction.reciterName,
                    style: text.headlineMedium?.copyWith(
                      fontWeight: FontWeight.w800,
                      height: 1.3,
                      color: scheme.onSurface,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    known
                        ? 'الهامش ${prediction.rankingScore.toStringAsFixed(3)} (أعلى من حد القبول ${prediction.threshold.toStringAsFixed(3)}).'
                        : 'أقرب هامش ${prediction.rankingScore.toStringAsFixed(3)} (أقل من حد القبول ${prediction.threshold.toStringAsFixed(3)}).',
                    style: text.bodyMedium?.copyWith(
                      color: scheme.onSurfaceVariant,
                      height: 1.5,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Icon(Icons.schedule_rounded, size: 15, color: scheme.onSurfaceVariant),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          '$windowSummary • ${(prediction.elapsedMs / 1000).toStringAsFixed(1)} ث',
                          style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: 24),
            Text(
              'أقرب ثلاثة ترشيحات',
              style: text.titleMedium?.copyWith(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 10),
            Container(
              decoration: BoxDecoration(
                color: scheme.surfaceContainerLow,
                borderRadius: BorderRadius.circular(20),
                border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.35)),
              ),
              child: Column(
                children: [
                  for (var i = 0; i < prediction.top.length; i++) ...[
                    if (i > 0) const Divider(indent: 16, endIndent: 16),
                    ListTile(
                      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                      leading: Container(
                        width: 36,
                        height: 36,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: i == 0 && known
                              ? scheme.primaryContainer
                              : scheme.surfaceContainerHighest,
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Text(
                          '${i + 1}',
                          style: text.titleSmall?.copyWith(
                            fontWeight: FontWeight.w700,
                            color: i == 0 && known
                                ? scheme.onPrimaryContainer
                                : scheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                      title: Text(
                        prediction.top[i].name,
                        style: text.titleMedium?.copyWith(
                          fontWeight: i == 0 ? FontWeight.w700 : FontWeight.w500,
                        ),
                      ),
                      trailing: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                        decoration: BoxDecoration(
                          color: scheme.surfaceContainerHighest,
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Text(
                          prediction.top[i].score.toStringAsFixed(3),
                          textDirection: TextDirection.ltr,
                          style: text.labelLarge?.copyWith(
                            fontWeight: FontWeight.w700,
                            fontFeatures: const [FontFeature.tabularFigures()],
                            color: i == 0 && known ? scheme.primary : scheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 28),
            FilledButton.icon(
              onPressed: () => Navigator.of(context).pop(),
              icon: const Icon(Icons.refresh_rounded),
              label: const Text('محاولة جديدة'),
            ),
          ],
        ),
      ),
    );
  }
}
