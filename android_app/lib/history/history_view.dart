import 'package:material_ui/material_ui.dart';

import '../arabic_text.dart';
import 'history_entry.dart';

enum HistoryStatusFilter { any, recognized, unknown }

class HistoryFilter {
  const HistoryFilter({
    this.query = '',
    this.status = HistoryStatusFilter.any,
    this.source,
  });

  final String query;
  final HistoryStatusFilter status;
  final RecognitionSource? source;

  bool get isActive => query.trim().isNotEmpty || status != HistoryStatusFilter.any || source != null;
}

class HistorySection {
  HistorySection(this.title, List<RecognitionHistoryEntry> entries) : entries = List.unmodifiable(entries);

  final String title;
  final List<RecognitionHistoryEntry> entries;
}

const arabicMonths = <String>[
  'يناير',
  'فبراير',
  'مارس',
  'أبريل',
  'مايو',
  'يونيو',
  'يوليو',
  'أغسطس',
  'سبتمبر',
  'أكتوبر',
  'نوفمبر',
  'ديسمبر',
];

List<RecognitionHistoryEntry> applyHistoryFilter(
  List<RecognitionHistoryEntry> entries,
  HistoryFilter filter,
) {
  final query = normalizeArabic(filter.query);
  return [
    for (final entry in entries)
      if (_matches(entry, filter, query)) entry,
  ];
}

bool _matches(RecognitionHistoryEntry entry, HistoryFilter filter, String query) {
  if (filter.status == HistoryStatusFilter.recognized && !entry.isKnown) return false;
  if (filter.status == HistoryStatusFilter.unknown && entry.isKnown) return false;
  if (filter.source != null && entry.source != filter.source) return false;
  if (query.isEmpty) return true;
  if (normalizeArabic(entry.reciterName).contains(query)) return true;
  final surah = entry.surahName;
  if (surah != null && normalizeArabic(surah).contains(query)) return true;
  return false;
}

List<HistorySection> groupHistoryEntries(List<RecognitionHistoryEntry> entries, DateTime now) {
  final sorted = [...entries]..sort((a, b) {
    final byTime = b.recognizedAt.compareTo(a.recognizedAt);
    if (byTime != 0) return byTime;
    return b.id.compareTo(a.id);
  });
  final sections = <HistorySection>[];
  final buffer = <RecognitionHistoryEntry>[];
  String? currentTitle;
  for (final entry in sorted) {
    final title = historySectionTitle(entry.recognizedAt, now);
    if (currentTitle != title) {
      if (currentTitle != null) {
        sections.add(HistorySection(currentTitle, buffer.toList(growable: false)));
        buffer.clear();
      }
      currentTitle = title;
    }
    buffer.add(entry);
  }
  if (currentTitle != null) {
    sections.add(HistorySection(currentTitle, buffer.toList(growable: false)));
  }
  return sections;
}

String historySectionTitle(DateTime time, DateTime now) {
  final day = DateTime(time.year, time.month, time.day);
  final today = DateTime(now.year, now.month, now.day);
  if (day == today) return 'اليوم';
  if (day == today.subtract(const Duration(days: 1))) return 'أمس';
  final month = arabicMonths[time.month - 1];
  if (time.year == now.year) return '${time.day} $month';
  return '${time.day} $month ${time.year}';
}

String formatArabicTime(DateTime time) {
  final suffix = time.hour < 12 ? 'ص' : 'م';
  final hour12 = time.hour % 12 == 0 ? 12 : time.hour % 12;
  final minute = time.minute.toString().padLeft(2, '0');
  return '$hour12:$minute $suffix';
}

String formatHistoryWhen(DateTime time, DateTime now) {
  return '${historySectionTitle(time, now)}، ${formatArabicTime(time)}';
}

String formatDurationLabel(double seconds) {
  if (seconds.isNaN || seconds.isInfinite || seconds < 0) return '';
  final total = seconds.round();
  if (total < 60) return '$total ث';
  final minutes = total ~/ 60;
  final remain = (total % 60).toString().padLeft(2, '0');
  return '$minutes:$remain';
}

String historySourceLabel(RecognitionSource source) {
  switch (source) {
    case RecognitionSource.microphone:
      return 'ميكروفون';
    case RecognitionSource.importedFile:
      return 'ملف صوتي';
    case RecognitionSource.sharedFile:
      return 'ملف مشارك';
  }
}

IconData historySourceIcon(RecognitionSource source) {
  switch (source) {
    case RecognitionSource.microphone:
      return Icons.mic_rounded;
    case RecognitionSource.importedFile:
      return Icons.audio_file_rounded;
    case RecognitionSource.sharedFile:
      return Icons.share_rounded;
  }
}

TextDirection? fileNameTextDirection(String name) {
  switch (fileNameDirection(name)) {
    case TextDirectionHint.ltr:
      return TextDirection.ltr;
    case TextDirectionHint.rtl:
      return TextDirection.rtl;
    case TextDirectionHint.inherit:
      return null;
  }
}
