import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../engine/prediction.dart';
import '../engine/quran/quran_prediction.dart';
import 'history_entry.dart';

const historySchemaVersion = 1;
const _historyFileName = 'recognition_history.json';

class RecognitionHistoryStore extends ChangeNotifier {
  // The directory argument stays public so tests can inject storage.
  // ignore: prefer_initializing_formals
  RecognitionHistoryStore({
    Directory? directory,
    DateTime Function()? now,
  }) : _directory = directory,
       _now = now ?? DateTime.now;

  Directory? _directory;
  final DateTime Function() _now;
  final List<RecognitionHistoryEntry> _entries = [];
  var _loaded = false;
  var _sequence = 0;
  String? _lastAttemptKey;
  Future<void> _tail = Future<void>.value();

  List<RecognitionHistoryEntry> get entries => List.unmodifiable(_entries);

  bool contains(String id) => _entries.any((entry) => entry.id == id);

  Future<void> load() {
    return _sync(() async {
      await _ensureLoaded();
      _publish();
    });
  }

  /// Saves one completed recognition. The same [attemptKey] is ignored so a
  /// repeated callback cannot create a second row for one attempt.
  Future<RecognitionHistoryEntry?> record({
    required Prediction prediction,
    required RecognitionSource source,
    String? fileName,
    DateTime? recognizedAt,
    String? attemptKey,
    String? id,
    QuranPrediction? quranPrediction,
  }) {
    return _sync(() async {
      await _ensureLoaded();
      if (attemptKey != null && attemptKey == _lastAttemptKey && _entries.isNotEmpty) {
        return _entries.first;
      }
      final entry = RecognitionHistoryEntry.capture(
        id: (id == null || id.isEmpty) ? _newId() : id,
        prediction: prediction,
        source: source,
        recognizedAt: recognizedAt ?? _now(),
        fileName: fileName,
        quranPrediction: quranPrediction,
      );
      if (_entries.any((item) => item.id == entry.id)) return entry;
      _entries.add(entry);
      _sort();
      _lastAttemptKey = attemptKey;
      _publish();
      await _write();
      return entry;
    });
  }

  Future<RecognitionHistoryEntry?> delete(String id) {
    return _sync(() async {
      await _ensureLoaded();
      final index = _entries.indexWhere((entry) => entry.id == id);
      if (index < 0) return null;
      final removed = _entries.removeAt(index);
      _publish();
      await _write();
      return removed;
    });
  }

  Future<List<RecognitionHistoryEntry>> deleteMany(Set<String> ids) {
    return _sync(() async {
      await _ensureLoaded();
      if (ids.isEmpty) return const [];
      final removed = _entries.where((entry) => ids.contains(entry.id)).toList(growable: false);
      if (removed.isEmpty) return const [];
      _entries.removeWhere((entry) => ids.contains(entry.id));
      _publish();
      await _write();
      return removed;
    });
  }

  Future<List<RecognitionHistoryEntry>> clear() {
    return _sync(() async {
      await _ensureLoaded();
      final removed = List<RecognitionHistoryEntry>.from(_entries);
      _entries.clear();
      _lastAttemptKey = null;
      _publish();
      await _write();
      return removed;
    });
  }

  Future<void> restore(RecognitionHistoryEntry entry) {
    return restoreAll([entry]);
  }

  Future<void> restoreAll(List<RecognitionHistoryEntry> items) {
    return _sync(() async {
      await _ensureLoaded();
      final ids = _entries.map((entry) => entry.id).toSet();
      for (final item in items) {
        if (ids.add(item.id)) _entries.add(item);
      }
      _sort();
      _publish();
      await _write();
    });
  }

  void _publish() {
    notifyListeners();
  }

  Future<T> _sync<T>(Future<T> Function() action) async {
    final previous = _tail;
    final gate = Completer<void>();
    _tail = gate.future;
    await previous;
    try {
      return await action();
    } finally {
      gate.complete();
    }
  }

  Future<void> _ensureLoaded() async {
    if (_loaded) return;
    await _read();
    _loaded = true;
  }

  Future<void> _read() async {
    final file = await _file();
    if (!await file.exists()) {
      _entries.clear();
      return;
    }
    try {
      final raw = await file.readAsString();
      if (raw.trim().isEmpty) {
        _entries
          ..clear()
          ..addAll(const []);
        return;
      }
      final decoded = jsonDecode(raw);
      if (decoded is! Map || decoded['entries'] is! List) {
        throw const FormatException('سجل غير صالح.');
      }
      final next = <RecognitionHistoryEntry>[];
      for (final item in decoded['entries'] as List) {
        if (item is! Map) continue;
        try {
          next.add(RecognitionHistoryEntry.fromJson(item));
        } on FormatException {
          // Skip a single damaged row and keep the rest of the history.
        }
      }
      _entries
        ..clear()
        ..addAll(next);
      _sort();
    } catch (_) {
      _entries.clear();
      final damaged = File('${file.path}.bad');
      try {
        if (await damaged.exists()) await damaged.delete();
        await file.rename(damaged.path);
      } catch (_) {
        try {
          await file.delete();
        } catch (_) {}
      }
    }
  }

  Future<void> _write() async {
    final file = await _file();
    final payload = const JsonEncoder.withIndent('  ').convert({
      'version': historySchemaVersion,
      'entries': [for (final entry in _entries) entry.toJson()],
    });
    final temporary = File('${file.path}.tmp');
    try {
      await temporary.writeAsString(payload, flush: true);
      if (await file.exists()) {
        try {
          await temporary.rename(file.path);
          return;
        } catch (_) {
          await file.delete();
        }
      }
      await temporary.rename(file.path);
    } catch (_) {
      try {
        if (await temporary.exists()) await temporary.delete();
      } catch (_) {}
    }
  }

  Future<File> _file() async {
    final directory = await _supportDirectory();
    if (!await directory.exists()) {
      await directory.create(recursive: true);
    }
    return File('${directory.path}${Platform.pathSeparator}$_historyFileName');
  }

  Future<Directory> _supportDirectory() async {
    final existing = _directory;
    if (existing != null) return existing;
    final resolved = await getApplicationSupportDirectory();
    _directory = resolved;
    return resolved;
  }

  void _sort() {
    _entries.sort((a, b) {
      final byTime = b.recognizedAt.compareTo(a.recognizedAt);
      if (byTime != 0) return byTime;
      return b.id.compareTo(a.id);
    });
  }

  String _newId() {
    _sequence += 1;
    return '${_now().microsecondsSinceEpoch}-$_sequence';
  }
}
