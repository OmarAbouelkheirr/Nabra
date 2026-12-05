import 'package:material_ui/material_ui.dart';

import '../engine/prediction.dart';
import '../history/history_view.dart';

class ResultPage extends StatelessWidget {
  const ResultPage({
    super.key,
    required this.prediction,
    this.fromHistory = false,
    this.whenLabel,
    this.sourceLabel,
    this.fileName,
  });

  final Prediction prediction;
  final bool fromHistory;
  final String? whenLabel;
  final String? sourceLabel;
  final String? fileName;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final known = prediction.isKnown;

    final heroBg = known
        ? scheme.primaryContainer.withValues(alpha: 0.55)
        : scheme.errorContainer.withValues(alpha: 0.45);
    final heroBorder = known
        ? scheme.primary.withValues(alpha: 0.3)
        : scheme.error.withValues(alpha: 0.3);
    final heroAccent = known ? scheme.primary : scheme.error;

    return Scaffold(
      appBar: AppBar(title: Text(fromHistory ? 'تلاوة محفوظة' : 'النتيجة')),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
          child: known
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Spacer(),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 36),
                      decoration: BoxDecoration(
                        color: heroBg,
                        borderRadius: BorderRadius.circular(28),
                        border: Border.all(color: heroBorder),
                      ),
                      child: Column(
                        children: [
                          Container(
                            width: 60,
                            height: 60,
                            decoration: BoxDecoration(
                              color: heroAccent.withValues(alpha: 0.16),
                              shape: BoxShape.circle,
                            ),
                            child: Icon(
                              Icons.verified_rounded,
                              size: 32,
                              color: heroAccent,
                            ),
                          ),
                          const SizedBox(height: 16),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
                            decoration: BoxDecoration(
                              color: heroAccent.withValues(alpha: 0.14),
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              'تم التعرّف على القارئ',
                              style: text.labelLarge?.copyWith(
                                color: heroAccent,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          const SizedBox(height: 20),
                          Text(
                            prediction.reciterName,
                            textAlign: TextAlign.center,
                            style: text.headlineMedium?.copyWith(
                              fontWeight: FontWeight.w800,
                              height: 1.35,
                              color: scheme.onSurface,
                            ),
                          ),
                          _contextBlock(context, centered: true),
                        ],
                      ),
                    ),
                    const Spacer(),
                    _action(context),
                  ],
                )
              : ListView(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(24),
                      decoration: BoxDecoration(
                        color: heroBg,
                        borderRadius: BorderRadius.circular(24),
                        border: Border.all(color: heroBorder),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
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
                                  Icons.help_outline_rounded,
                                  size: 16,
                                  color: heroAccent,
                                ),
                                const SizedBox(width: 6),
                                Text(
                                  'لم يتم التعرّف عليه',
                                  style: text.labelLarge?.copyWith(
                                    color: heroAccent,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 16),
                          Text(
                            prediction.reciterName,
                            style: text.headlineSmall?.copyWith(
                              fontWeight: FontWeight.w800,
                              height: 1.3,
                              color: scheme.onSurface,
                            ),
                          ),
                          const SizedBox(height: 8),
                          Text(
                            'لم نتمكن من مطابقة الصوت مع القرّاء المسجلين، ولكن هذه أقرب الأصوات المشابهة:',
                            style: text.bodyMedium?.copyWith(
                              color: scheme.onSurfaceVariant,
                              height: 1.55,
                            ),
                          ),
                          _contextBlock(context, centered: false),
                        ],
                      ),
                    ),
                    if (prediction.top.isNotEmpty) ...[
                      const SizedBox(height: 24),
                      Text(
                        'أقرب ثلاثة قرّاء',
                        style: text.titleMedium?.copyWith(fontWeight: FontWeight.w700),
                      ),
                      const SizedBox(height: 10),
                      Container(
                        decoration: BoxDecoration(
                          color: scheme.surfaceContainerLow,
                          borderRadius: BorderRadius.circular(20),
                          border: Border.all(
                            color: scheme.outlineVariant.withValues(alpha: 0.35),
                          ),
                        ),
                        child: Column(
                          children: [
                            for (var i = 0; i < prediction.top.length; i++) ...[
                              if (i > 0) const Divider(indent: 16, endIndent: 16),
                              ListTile(
                                contentPadding: const EdgeInsets.symmetric(
                                  horizontal: 16,
                                  vertical: 6,
                                ),
                                leading: Container(
                                  width: 36,
                                  height: 36,
                                  alignment: Alignment.center,
                                  decoration: BoxDecoration(
                                    color: scheme.surfaceContainerHighest,
                                    borderRadius: BorderRadius.circular(12),
                                  ),
                                  child: Text(
                                    '${i + 1}',
                                    style: text.titleSmall?.copyWith(
                                      fontWeight: FontWeight.w700,
                                      color: scheme.onSurfaceVariant,
                                    ),
                                  ),
                                ),
                                title: Text(
                                  prediction.top[i].name,
                                  style: text.titleMedium?.copyWith(
                                    fontWeight: i == 0 ? FontWeight.w700 : FontWeight.w500,
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ],
                    const SizedBox(height: 28),
                    _action(context),
                  ],
                ),
        ),
      ),
    );
  }

  Widget _contextBlock(BuildContext context, {required bool centered}) {
    if (!fromHistory) return const SizedBox.shrink();
    final text = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    final parts = <String>[
      if (whenLabel != null && whenLabel!.trim().isNotEmpty) whenLabel!.trim(),
      if (sourceLabel != null && sourceLabel!.trim().isNotEmpty) sourceLabel!.trim(),
    ];
    final name = fileName?.trim();
    if (parts.isEmpty && (name == null || name.isEmpty)) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 14),
      child: Column(
        crossAxisAlignment: centered ? CrossAxisAlignment.center : CrossAxisAlignment.start,
        children: [
          if (parts.isNotEmpty)
            Text(
              parts.join(' · '),
              textAlign: centered ? TextAlign.center : TextAlign.start,
              style: text.bodyMedium?.copyWith(
                color: scheme.onSurfaceVariant,
                height: 1.5,
              ),
            ),
          if (name != null && name.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              name,
              textAlign: centered ? TextAlign.center : TextAlign.start,
              textDirection: fileNameTextDirection(name),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
            ),
          ],
        ],
      ),
    );
  }

  Widget _actionIcon(BuildContext context) {
    final icon = Icon(fromHistory ? Icons.arrow_back_rounded : Icons.refresh_rounded);
    if (!fromHistory || Directionality.of(context) != TextDirection.rtl) return icon;
    return Transform.flip(flipX: true, child: icon);
  }

  Widget _action(BuildContext context) {
    return FilledButton.icon(
      onPressed: () => Navigator.of(context).pop(),
      icon: _actionIcon(context),
      label: Text(fromHistory ? 'رجوع' : 'محاولة جديدة'),
    );
  }
}
