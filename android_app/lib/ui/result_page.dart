import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../engine/prediction.dart';
import '../engine/quran/quran_prediction.dart';
import '../history/history_view.dart';

class ResultPage extends StatelessWidget {
  const ResultPage({
    super.key,
    this.prediction,
    this.quranPrediction,
    this.fromHistory = false,
    this.whenLabel,
    this.sourceLabel,
    this.fileName,
  });

  final Prediction? prediction;
  final QuranPrediction? quranPrediction;
  final bool fromHistory;
  final String? whenLabel;
  final String? sourceLabel;
  final String? fileName;

  @override
  Widget build(BuildContext context) {
    final reciter = prediction;
    final quran = quranPrediction;
    final hasQuranSection = quran != null;

    // Preserve the centered hero layout when only a known reciter is displayed (legacy/no-Quran).
    if (!hasQuranSection && reciter != null && reciter.isKnown) {
      return Scaffold(
        appBar: AppBar(title: Text(fromHistory ? 'تلاوة محفوظة' : 'النتيجة')),
        body: SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Spacer(),
                _buildKnownReciterCard(context, reciter, compact: false),
                const Spacer(),
                _action(context),
              ],
            ),
          ),
        ),
      );
    }

    return Scaffold(
      appBar: AppBar(title: Text(fromHistory ? 'تلاوة محفوظة' : 'النتيجة')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
          children: [
            if (reciter != null) ...[
              if (reciter.isKnown)
                _buildKnownReciterCard(context, reciter, compact: hasQuranSection)
              else
                _buildUnknownReciterCard(context, reciter),
            ] else ...[
              _buildReciterUnavailableCard(context),
            ],
            if (quran != null) ...[
              const SizedBox(height: 18),
              _buildQuranSection(context, quran),
            ],
            if (reciter != null && !reciter.isKnown && reciter.top.isNotEmpty) ...[
              const SizedBox(height: 22),
              _buildClosestReciters(context, reciter),
            ],
            const SizedBox(height: 28),
            _action(context),
          ],
        ),
      ),
    );
  }

  Widget _buildKnownReciterCard(
    BuildContext context,
    Prediction reciter, {
    required bool compact,
  }) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final heroBg = scheme.primaryContainer.withValues(alpha: 0.55);
    final heroBorder = scheme.primary.withValues(alpha: 0.3);
    final heroAccent = scheme.primary;

    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: 24,
        vertical: compact ? 24 : 36,
      ),
      decoration: BoxDecoration(
        color: heroBg,
        borderRadius: BorderRadius.circular(compact ? 24 : 28),
        border: Border.all(color: heroBorder),
      ),
      child: Column(
        children: [
          Container(
            width: compact ? 50 : 60,
            height: compact ? 50 : 60,
            decoration: BoxDecoration(
              color: heroAccent.withValues(alpha: 0.16),
              shape: BoxShape.circle,
            ),
            child: Icon(
              Icons.verified_rounded,
              size: compact ? 28 : 32,
              color: heroAccent,
            ),
          ),
          const SizedBox(height: 14),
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
          const SizedBox(height: 16),
          Text(
            reciter.reciterName,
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
    );
  }

  Widget _buildUnknownReciterCard(BuildContext context, Prediction reciter) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final heroBg = scheme.errorContainer.withValues(alpha: 0.45);
    final heroBorder = scheme.error.withValues(alpha: 0.3);
    final heroAccent = scheme.error;

    return Container(
      padding: const EdgeInsets.all(22),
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
                Icon(Icons.help_outline_rounded, size: 16, color: heroAccent),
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
          const SizedBox(height: 14),
          Text(
            reciter.reciterName,
            style: text.headlineSmall?.copyWith(
              fontWeight: FontWeight.w800,
              height: 1.3,
              color: scheme.onSurface,
            ),
          ),
          const SizedBox(height: 6),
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
    );
  }

  Widget _buildReciterUnavailableCard(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.4)),
      ),
      child: Row(
        children: [
          Icon(Icons.person_off_outlined, color: scheme.onSurfaceVariant, size: 22),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              'تعذّر التعرّف على القارئ',
              style: text.bodyMedium?.copyWith(
                color: scheme.onSurfaceVariant,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildClosestReciters(BuildContext context, Prediction reciter) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'أقرب ثلاثة قرّاء',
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
              for (var i = 0; i < reciter.top.length; i++) ...[
                if (i > 0) const Divider(indent: 16, endIndent: 16),
                ListTile(
                  contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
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
                    reciter.top[i].name,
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
    );
  }

  Widget _buildQuranSection(BuildContext context, QuranPrediction quran) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;

    if (quran.hasPassage) {
      return Container(
        key: const Key('quran-result-card'),
        padding: const EdgeInsets.all(20),
        decoration: BoxDecoration(
          color: scheme.surfaceContainerLow,
          borderRadius: BorderRadius.circular(24),
          border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.4)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                  decoration: BoxDecoration(
                    color: scheme.primary.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.menu_book_rounded, size: 15, color: scheme.primary),
                      const SizedBox(width: 6),
                      Text(
                        'تم التعرّف على التلاوة',
                        style: text.labelLarge?.copyWith(
                          color: scheme.primary,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                ),
                const Spacer(),
                if (quran.status == QuranRecognitionStatus.partial)
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                    decoration: BoxDecoration(
                      color: scheme.tertiaryContainer.withValues(alpha: 0.65),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      'جزء من الآية',
                      style: text.labelSmall?.copyWith(
                        color: scheme.onTertiaryContainer,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 16),
            for (var i = 0; i < quran.passages.length; i++) ...[
              if (i > 0) ...[
                const SizedBox(height: 16),
                const Divider(),
                const SizedBox(height: 16),
              ],
              _buildPassageBlock(context, quran.passages[i]),
            ],
            const SizedBox(height: 16),
            const Divider(),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                TextButton.icon(
                  onPressed: () => _copyQuranText(context, quran),
                  icon: const Icon(Icons.copy_rounded, size: 18),
                  label: const Text('نسخ الآيات'),
                ),
                TextButton.icon(
                  onPressed: () => _copyFullResult(context, quran),
                  icon: const Icon(Icons.share_rounded, size: 18),
                  label: const Text('مشاركة النتيجة'),
                ),
              ],
            ),
          ],
        ),
      );
    }

    if (quran.status == QuranRecognitionStatus.ambiguous) {
      return Container(
        key: const Key('quran-ambiguous-card'),
        padding: const EdgeInsets.all(20),
        decoration: BoxDecoration(
          color: scheme.surfaceContainerLow,
          borderRadius: BorderRadius.circular(22),
          border: Border.all(color: scheme.tertiary.withValues(alpha: 0.35)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.auto_stories_outlined, size: 20, color: scheme.tertiary),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'لم نتمكن من تحديد الآية بدقة',
                    style: text.titleMedium?.copyWith(fontWeight: FontWeight.w700),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              'هذه العبارة تتكرر في أكثر من موضع. سجّل مقطعًا أطول لتحديد الآية بدقة.',
              style: text.bodyMedium?.copyWith(
                color: scheme.onSurfaceVariant,
                height: 1.55,
              ),
            ),
            if (quran.alternatives.isNotEmpty) ...[
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final alt in quran.alternatives.take(3))
                    Chip(
                      label: Text('${alt.surahTitle} · ${alt.ayahRangeLabel}'),
                    ),
                ],
              ),
            ],
          ],
        ),
      );
    }

    final message = quran.status == QuranRecognitionStatus.insufficientAudio
        ? 'المقطع قصير جدًا لتحديد الآية'
        : 'تعذّر تحديد السورة والآية';

    return Container(
      key: const Key('quran-unavailable-card'),
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.35)),
      ),
      child: Row(
        children: [
          Icon(Icons.menu_book_outlined, size: 20, color: scheme.onSurfaceVariant),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              message,
              style: text.bodyMedium?.copyWith(
                color: scheme.onSurfaceVariant,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPassageBlock(BuildContext context, QuranPassage passage) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final canonicalText = passage.formattedCanonicalText;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          passage.surahTitle,
          style: text.titleLarge?.copyWith(
            fontWeight: FontWeight.w800,
            color: scheme.onSurface,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          passage.ayahRangeLabel,
          style: text.bodyMedium?.copyWith(
            color: scheme.primary,
            fontWeight: FontWeight.w700,
          ),
        ),
        if (canonicalText.isNotEmpty) ...[
          const SizedBox(height: 14),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            decoration: BoxDecoration(
              color: scheme.surface,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.3)),
            ),
            child: Directionality(
              textDirection: TextDirection.rtl,
              child: SelectableText(
                canonicalText,
                textAlign: TextAlign.right,
                style: TextStyle(
                  fontFamily: 'AmiriQuran',
                  fontSize: 22,
                  height: 2.05,
                  color: scheme.onSurface,
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }

  Future<void> _copyQuranText(BuildContext context, QuranPrediction quran) async {
    final buffer = StringBuffer();
    for (var i = 0; i < quran.passages.length; i++) {
      final p = quran.passages[i];
      if (i > 0) buffer.writeln();
      buffer.writeln('${p.surahTitle} (${p.ayahRangeLabel})');
      if (p.formattedCanonicalText.isNotEmpty) {
        buffer.writeln(p.formattedCanonicalText);
      }
    }
    await Clipboard.setData(ClipboardData(text: buffer.toString().trim()));
    if (!context.mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(const SnackBar(content: Text('تم نسخ النص القرآني')));
  }

  Future<void> _copyFullResult(BuildContext context, QuranPrediction quran) async {
    final lines = <String>[];
    final reciter = prediction;
    if (reciter != null && reciter.isKnown) {
      lines.add('القارئ: ${reciter.reciterName}');
    }
    for (final p in quran.passages) {
      lines.add('${p.surahTitle} — ${p.ayahRangeLabel}');
      if (p.formattedCanonicalText.isNotEmpty) {
        lines.add(p.formattedCanonicalText);
      }
    }
    await Clipboard.setData(ClipboardData(text: lines.join('\n')));
    if (!context.mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(const SnackBar(content: Text('تم نسخ النتيجة للمشاركة')));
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
