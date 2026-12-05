import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../engine/quran/quran_dataset.dart';
import '../history/history_entry.dart';
import '../history/history_store.dart';
import '../history/history_view.dart';
import 'result_page.dart';

class HistoryPage extends StatefulWidget {
  const HistoryPage({
    super.key,
    required this.store,
    this.quranDataset,
    this.clock,
    this.onRecognize,
  });

  final RecognitionHistoryStore store;
  final QuranDataset? quranDataset;
  final DateTime Function()? clock;
  final VoidCallback? onRecognize;

  @override
  State<HistoryPage> createState() => _HistoryPageState();
}

class _HistoryPageState extends State<HistoryPage> {
  final _search = TextEditingController();
  final _selected = <String>{};
  var _query = '';
  var _selecting = false;
  var _status = HistoryStatusFilter.any;
  RecognitionSource? _source;

  @override
  void initState() {
    super.initState();
    widget.store.addListener(_onStore);
    unawaited(widget.store.load());
  }

  @override
  void dispose() {
    widget.store.removeListener(_onStore);
    _search.dispose();
    super.dispose();
  }

  void _onStore() {
    if (!mounted) return;
    final ids = widget.store.entries.map((entry) => entry.id).toSet();
    final before = _selected.length;
    _selected.removeWhere((id) => !ids.contains(id));
    if (before > 0 && _selected.isEmpty) _selecting = false;
    setState(() {});
  }

  DateTime get _now => widget.clock?.call() ?? DateTime.now();

  HistoryFilter get _filter => HistoryFilter(query: _query, status: _status, source: _source);

  void _open(RecognitionHistoryEntry entry) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => ResultPage(
          prediction: entry.toPrediction(),
          quranPrediction: entry.toQuranPrediction(widget.quranDataset),
          fromHistory: true,
          whenLabel: formatHistoryWhen(entry.recognizedAt, _now),
          sourceLabel: historySourceLabel(entry.source),
          fileName: entry.fileName,
        ),
      ),
    );
  }

  void _toggle(RecognitionHistoryEntry entry) {
    setState(() {
      if (!_selected.add(entry.id)) _selected.remove(entry.id);
      _selecting = _selected.isNotEmpty;
    });
  }

  void _exitSelection() {
    setState(() {
      _selecting = false;
      _selected.clear();
    });
  }

  Future<void> _deleteOne(RecognitionHistoryEntry entry) async {
    final removed = await widget.store.delete(entry.id);
    if (!mounted || removed == null) return;
    _undo('تم حذف التلاوة من السجل', () => widget.store.restore(removed));
  }

  Future<void> _deleteSelected() async {
    if (_selected.isEmpty) return;
    final count = _selected.length;
    final confirmed = await _confirm(
      title: 'حذف التلاوات المحددة',
      message: count == 1 ? 'هل تريد حذف هذه التلاوة من السجل؟' : 'هل تريد حذف $count تلاوات من السجل؟',
      action: 'حذف',
    );
    if (!confirmed || !mounted) return;
    final removed = await widget.store.deleteMany(Set<String>.of(_selected));
    if (!mounted || removed.isEmpty) return;
    setState(() {
      _selected.clear();
      _selecting = false;
    });
    _undo(
      removed.length == 1 ? 'تم حذف التلاوة من السجل' : 'تم حذف التلاوات المحددة',
      () => widget.store.restoreAll(removed),
    );
  }

  Future<void> _clearAll() async {
    if (widget.store.entries.isEmpty) return;
    final confirmed = await _confirm(
      title: 'مسح السجل',
      message: 'هل تريد حذف كل التلاوات المحفوظة من هذا الجهاز؟',
      action: 'مسح السجل',
    );
    if (!confirmed || !mounted) return;
    final removed = await widget.store.clear();
    if (!mounted || removed.isEmpty) return;
    setState(() {
      _selected.clear();
      _selecting = false;
    });
    _undo('تم مسح السجل', () => widget.store.restoreAll(removed));
  }

  void _undo(String message, Future<void> Function() restore) {
    final messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        duration: const Duration(seconds: 4),
        content: Text(message),
        action: SnackBarAction(
          label: 'تراجع',
          onPressed: () => unawaited(restore()),
        ),
      ),
    );
  }

  Future<bool> _confirm({
    required String title,
    required String message,
    required String action,
  }) async {
    final scheme = Theme.of(context).colorScheme;
    final result = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('تراجع'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              minimumSize: const Size(88, 48),
              backgroundColor: scheme.error,
              foregroundColor: scheme.onError,
            ),
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(action),
          ),
        ],
      ),
    );
    return result ?? false;
  }

  Future<void> _openFilters() {
    return showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (context) {
        return StatefulBuilder(
          builder: (context, setSheet) {
            void update(VoidCallback change) {
              setState(change);
              setSheet(() {});
            }

            return SafeArea(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'تصفية السجل',
                      style: Theme.of(context).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 16),
                    Text(
                      'الحالة',
                      style: Theme.of(context).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        _filterChip('الكل', _status == HistoryStatusFilter.any, () {
                          update(() => _status = HistoryStatusFilter.any);
                        }),
                        _filterChip('تم التعرّف', _status == HistoryStatusFilter.recognized, () {
                          update(() => _status = HistoryStatusFilter.recognized);
                        }),
                        _filterChip('غير معروف', _status == HistoryStatusFilter.unknown, () {
                          update(() => _status = HistoryStatusFilter.unknown);
                        }),
                      ],
                    ),
                    const SizedBox(height: 18),
                    Text(
                      'المصدر',
                      style: Theme.of(context).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        _filterChip('الكل', _source == null, () => update(() => _source = null)),
                        for (final source in RecognitionSource.values)
                          _filterChip(historySourceLabel(source), _source == source, () {
                            update(() => _source = source);
                          }),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: TextButton(
                        onPressed: _filter.isActive
                            ? () => update(() {
                                _status = HistoryStatusFilter.any;
                                _source = null;
                              })
                            : null,
                        child: const Text('مسح التصفية'),
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  Widget _filterChip(String label, bool selected, VoidCallback onSelected) {
    return FilterChip(
      label: Text(label),
      selected: selected,
      onSelected: (_) => onSelected(),
      showCheckmark: selected,
    );
  }

  void _recognize() {
    if (widget.onRecognize != null) {
      widget.onRecognize!();
      return;
    }
    Navigator.of(context).maybePop();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final all = widget.store.entries;
    final visible = applyHistoryFilter(all, _filter);
    final sections = groupHistoryEntries(visible, _now);
    final noHistory = all.isEmpty;
    final noMatches = !noHistory && visible.isEmpty;

    return PopScope(
      canPop: !_selecting,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _selecting) _exitSelection();
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(_selecting ? (_selected.isEmpty ? 'تحديد' : 'تم تحديد ${_selected.length}') : 'السجل'),
          leading: _selecting
              ? IconButton(
                  tooltip: 'إلغاء التحديد',
                  onPressed: _exitSelection,
                  icon: const Icon(Icons.close_rounded),
                )
              : null,
          actions: _selecting
              ? [
                  IconButton(
                    tooltip: 'حذف المحدد',
                    onPressed: _selected.isEmpty ? null : () => unawaited(_deleteSelected()),
                    icon: const Icon(Icons.delete_outline_rounded),
                  ),
                ]
              : [
                  if (!noHistory)
                    IconButton(
                      tooltip: 'تصفية',
                      onPressed: () => unawaited(_openFilters()),
                      icon: Badge(
                        isLabelVisible: _status != HistoryStatusFilter.any || _source != null,
                        smallSize: 8,
                        child: const Icon(Icons.tune_rounded),
                      ),
                    ),
                  if (!noHistory)
                    PopupMenuButton<String>(
                      tooltip: 'المزيد',
                      onSelected: (value) {
                        if (value == 'select') {
                          setState(() => _selecting = true);
                        } else if (value == 'clear') {
                          unawaited(_clearAll());
                        }
                      },
                      itemBuilder: (context) => const [
                        PopupMenuItem(value: 'select', child: Text('تحديد')),
                        PopupMenuItem(value: 'clear', child: Text('مسح السجل')),
                      ],
                    ),
                ],
        ),
        body: SafeArea(
          child: noHistory
              ? _EmptyHistory(onRecognize: _recognize)
              : Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                      child: TextField(
                        key: const Key('history-search'),
                        controller: _search,
                        textInputAction: TextInputAction.search,
                        decoration: InputDecoration(
                          hintText: 'ابحث باسم القارئ...',
                          prefixIcon: const Icon(Icons.search_rounded),
                          suffixIcon: _query.isEmpty
                              ? null
                              : IconButton(
                                  tooltip: 'مسح البحث',
                                  onPressed: () {
                                    _search.clear();
                                    setState(() => _query = '');
                                  },
                                  icon: const Icon(Icons.close_rounded),
                                ),
                        ),
                        onChanged: (value) => setState(() => _query = value),
                      ),
                    ),
                    Expanded(
                      child: noMatches
                          ? _NoMatches(
                              onClear: () {
                                _search.clear();
                                setState(() {
                                  _query = '';
                                  _status = HistoryStatusFilter.any;
                                  _source = null;
                                });
                              },
                            )
                          : ListView(
                              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                              padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
                              children: [
                                for (final section in sections) ...[
                                  Padding(
                                    padding: const EdgeInsets.fromLTRB(4, 16, 4, 6),
                                    child: Semantics(
                                      header: true,
                                      child: Text(
                                        section.title,
                                        style: text.labelLarge?.copyWith(
                                          color: scheme.onSurfaceVariant,
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                    ),
                                  ),
                                  for (var i = 0; i < section.entries.length; i++) ...[
                                    _HistoryTile(
                                      entry: entryAt(section, i),
                                      selected: _selected.contains(section.entries[i].id),
                                      selecting: _selecting,
                                      onOpen: () => _open(section.entries[i]),
                                      onToggle: () => _toggle(section.entries[i]),
                                      onDelete: () => unawaited(_deleteOne(section.entries[i])),
                                    ),
                                    if (i != section.entries.length - 1)
                                      Divider(color: scheme.outlineVariant.withValues(alpha: 0.35)),
                                  ],
                                ],
                              ],
                            ),
                    ),
                  ],
                ),
        ),
      ),
    );
  }

  RecognitionHistoryEntry entryAt(HistorySection section, int index) => section.entries[index];
}

class _HistoryTile extends StatelessWidget {
  const _HistoryTile({
    required this.entry,
    required this.selected,
    required this.selecting,
    required this.onOpen,
    required this.onToggle,
    required this.onDelete,
  });

  final RecognitionHistoryEntry entry;
  final bool selected;
  final bool selecting;
  final VoidCallback onOpen;
  final VoidCallback onToggle;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final known = entry.isKnown;
    final statusColor = known ? scheme.primary : scheme.tertiary;
    final duration = formatDurationLabel(entry.durationSec);
    final details = <String>[
      known ? 'تم التعرّف' : 'غير معروف',
      formatArabicTime(entry.recognizedAt),
      if (duration.isNotEmpty) duration,
    ];
    final fileName = entry.fileName;

    return InkWell(
      onTap: selecting ? onToggle : onOpen,
      onLongPress: () {
        Feedback.forLongPress(context);
        onToggle();
      },
      borderRadius: BorderRadius.circular(12),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 4),
        child: Row(
          children: [
            if (selecting) ...[
              Checkbox(
                value: selected,
                onChanged: (_) => onToggle(),
                visualDensity: VisualDensity.compact,
              ),
              const SizedBox(width: 4),
            ],
            Tooltip(
              message: historySourceLabel(entry.source),
              child: Container(
                width: 40,
                height: 40,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: known
                      ? scheme.primaryContainer.withValues(alpha: 0.7)
                      : scheme.tertiaryContainer.withValues(alpha: 0.7),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(
                  historySourceIcon(entry.source),
                  size: 20,
                  color: known ? scheme.onPrimaryContainer : scheme.onTertiaryContainer,
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    entry.reciterName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: text.titleMedium?.copyWith(fontWeight: FontWeight.w700),
                  ),
                  if (entry.quranSummaryLabel != null) ...[
                    const SizedBox(height: 2),
                    Text(
                      entry.quranSummaryLabel!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: text.bodySmall?.copyWith(
                        color: scheme.primary,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                  const SizedBox(height: 2),
                  Text.rich(
                    TextSpan(
                      children: [
                        TextSpan(
                          text: details.first,
                          style: text.bodySmall?.copyWith(
                            color: statusColor,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        TextSpan(
                          text: ' · ${details.skip(1).join(' · ')}',
                          style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                        ),
                      ],
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  if (fileName != null && fileName.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(
                      fileName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textDirection: fileNameTextDirection(fileName),
                      style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                    ),
                  ],
                ],
              ),
            ),
            if (!selecting)
              PopupMenuButton<String>(
                key: ValueKey('history-actions-${entry.id}'),
                tooltip: 'خيارات',
                onSelected: (value) {
                  if (value == 'delete') onDelete();
                },
                itemBuilder: (context) => const [
                  PopupMenuItem(value: 'delete', child: Text('حذف')),
                ],
              ),
          ],
        ),
      ),
    );
  }
}

class _EmptyHistory extends StatelessWidget {
  const _EmptyHistory({required this.onRecognize});

  final VoidCallback onRecognize;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 24),
        child: Column(
          key: const Key('history-empty'),
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 72,
              height: 72,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: scheme.primaryContainer.withValues(alpha: 0.7),
                shape: BoxShape.circle,
              ),
              child: Icon(Icons.history_rounded, color: scheme.onPrimaryContainer, size: 32),
            ),
            const SizedBox(height: 20),
            Text(
              'لا توجد تلاوات في السجل بعد',
              textAlign: TextAlign.center,
              style: text.titleLarge?.copyWith(fontWeight: FontWeight.w800),
            ),
            const SizedBox(height: 8),
            Text(
              'ستظهر نتائج التعرّف على التلاوات هنا تلقائيًا.',
              textAlign: TextAlign.center,
              style: text.bodyMedium?.copyWith(color: scheme.onSurfaceVariant, height: 1.6),
            ),
            const SizedBox(height: 24),
            SizedBox(
              width: double.infinity,
              child: FilledButton(
                onPressed: onRecognize,
                child: const Text('التعرّف على تلاوة'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _NoMatches extends StatelessWidget {
  const _NoMatches({required this.onClear});

  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return Center(
      child: Padding(
        key: const Key('history-no-matches'),
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.search_off_rounded, size: 48, color: scheme.onSurfaceVariant.withValues(alpha: 0.7)),
            const SizedBox(height: 12),
            Text(
              'لا توجد نتائج مطابقة',
              textAlign: TextAlign.center,
              style: text.titleMedium?.copyWith(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 6),
            Text(
              'جرّب تغيير البحث أو التصفية.',
              textAlign: TextAlign.center,
              style: text.bodyMedium?.copyWith(color: scheme.onSurfaceVariant, height: 1.5),
            ),
            const SizedBox(height: 8),
            TextButton(onPressed: onClear, child: const Text('مسح البحث والتصفية')),
          ],
        ),
      ),
    );
  }
}
