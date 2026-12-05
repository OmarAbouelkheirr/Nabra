import 'dart:async';

import 'package:flutter/foundation.dart';

import '../user_message.dart';
import 'shared_media.dart';

enum ShareStage { idle, preparing, extracting, recognizing, failed }

enum ShareSubmitKind { started, deferred, failed, cancelled }

class ShareSubmitResult {
  const ShareSubmitResult._(this.kind, this.message);

  final ShareSubmitKind kind;
  final String? message;

  const ShareSubmitResult.started() : this._(ShareSubmitKind.started, null);
  const ShareSubmitResult.deferred() : this._(ShareSubmitKind.deferred, null);
  const ShareSubmitResult.cancelled() : this._(ShareSubmitKind.cancelled, null);
  const ShareSubmitResult.failed(String message) : this._(ShareSubmitKind.failed, message);
}

typedef ShareRecognizer = Future<void> Function(Float32List samples, SharedFile file, int generation);

/// Owns one shared-media queue. Recognition itself stays in the callback so the
/// existing engine is reused and two attempts cannot run together.
class ShareSessionController extends ChangeNotifier {
  ShareSessionController({
    required this.cache,
    required this.decode,
    required this.discard,
    required this.cancelNative,
  });

  final Future<String> Function(String uri) cache;
  final Future<Float32List> Function(String path) decode;
  final Future<void> Function(String path) discard;
  final Future<void> Function() cancelNative;

  ShareRecognizer? recognize;

  ShareStage stage = ShareStage.idle;
  String? fileName;
  var isVideo = false;
  String? errorMessage;
  var canRetry = false;

  bool _hostBusy = false;
  bool _draining = false;
  bool _closed = false;
  int _generation = 0;
  _ShareJob? _active;
  _ShareJob? _failed;
  final List<_ShareJob> _queue = [];

  bool get isRunning =>
      stage == ShareStage.preparing || stage == ShareStage.extracting || stage == ShareStage.recognizing;

  bool get isHostBusy => _hostBusy;

  int get pendingCount => _queue.length + (_active == null ? 0 : 1);

  String get statusText {
    switch (stage) {
      case ShareStage.preparing:
        return msgPreparingFile;
      case ShareStage.extracting:
        return msgExtractingAudio;
      case ShareStage.recognizing:
        return msgAnalyzingRecitation;
      case ShareStage.failed:
        return errorMessage ?? msgGeneric;
      case ShareStage.idle:
        return '';
    }
  }

  bool isCurrent(int generation) => !_closed && generation == _generation;

  void setHostBusy(bool value) {
    final wasBusy = _hostBusy;
    if (wasBusy == value) return;
    _hostBusy = value;
    _notify();
    if (wasBusy && !value && !_closed) {
      unawaited(_drain());
    }
  }

  Future<ShareSubmitResult> submit(SharedFile file) async {
    if (_closed) return const ShareSubmitResult.failed(msgGeneric);
    final generation = _generation;
    final defer = _hostBusy || _draining || isRunning;
    if (!defer) {
      await _dropFailed();
      _show(ShareStage.preparing, file);
    }
    final String path;
    try {
      path = await cache(file.uri);
    } catch (error) {
      if (!_alive(generation)) return const ShareSubmitResult.cancelled();
      final message = userFacingMessage(error);
      if (!defer && !_closed) {
        fileName = file.displayName;
        isVideo = file.kind == SharedMediaKind.video;
        errorMessage = message;
        canRetry = false;
        stage = ShareStage.failed;
        _notify();
      }
      return ShareSubmitResult.failed(message);
    }
    if (!_alive(generation)) {
      await _safeDiscard(path);
      return const ShareSubmitResult.cancelled();
    }
    _queue.add(_ShareJob(file, path));
    if (_hostBusy || _draining) return const ShareSubmitResult.deferred();
    await _drain();
    return const ShareSubmitResult.started();
  }

  Future<void> retry() async {
    final failed = _failed;
    if (_closed || failed == null || _hostBusy || isRunning) return;
    _failed = null;
    canRetry = false;
    errorMessage = null;
    _queue.insert(0, failed);
    stage = ShareStage.idle;
    _notify();
    await _drain();
  }

  /// Stops the current shared file and drops anything still queued.
  /// Returns true when work in progress was cancelled.
  Future<bool> cancel() async {
    final wasRunning = isRunning;
    _generation += 1;
    final jobs = <_ShareJob>[
      ..._queue,
      ?_failed,
      ?_active,
    ];
    _queue.clear();
    _failed = null;
    _active = null;
    stage = ShareStage.idle;
    fileName = null;
    isVideo = false;
    errorMessage = null;
    canRetry = false;
    _notify();
    try {
      await cancelNative();
    } catch (_) {}
    final seen = <String>{};
    for (final job in jobs) {
      if (seen.add(job.path)) await _safeDiscard(job.path);
    }
    return wasRunning;
  }

  Future<void> _drain() async {
    if (_draining || _closed || _hostBusy) return;
    _draining = true;
    try {
      while (_queue.isNotEmpty && !_hostBusy && !_closed) {
        final job = _queue.removeAt(0);
        final generation = _generation;
        _active = job;
        _failed = null;
        _show(ShareStage.extracting, job.file);
        try {
          final samples = await decode(job.path);
          if (!_alive(generation)) {
            await _safeDiscard(job.path);
            return;
          }
          _show(ShareStage.recognizing, job.file);
          final callback = recognize;
          if (callback == null) throw StateError(msgGeneric);
          await callback(samples, job.file, generation);
          if (!_alive(generation)) {
            await _safeDiscard(job.path);
            return;
          }
          await _safeDiscard(job.path);
          if (!_alive(generation)) return;
          _active = null;
          stage = ShareStage.idle;
          fileName = null;
          isVideo = false;
          errorMessage = null;
          canRetry = false;
          _notify();
        } catch (error) {
          if (!_alive(generation)) {
            await _safeDiscard(job.path);
            return;
          }
          _active = null;
          _failed = job;
          stage = ShareStage.failed;
          errorMessage = userFacingMessage(error);
          canRetry = true;
          fileName = job.file.displayName;
          isVideo = job.file.kind == SharedMediaKind.video;
          _notify();
          return;
        }
      }
    } finally {
      _draining = false;
    }
    if (!_closed && _queue.isNotEmpty && !_hostBusy && _failed == null && stage != ShareStage.failed) {
      await _drain();
    }
  }

  void _show(ShareStage next, SharedFile file) {
    stage = next;
    fileName = file.displayName;
    isVideo = file.kind == SharedMediaKind.video;
    errorMessage = null;
    canRetry = false;
    _notify();
  }

  Future<void> _dropFailed() async {
    final failed = _failed;
    _failed = null;
    if (failed != null) await _safeDiscard(failed.path);
  }

  Future<void> _safeDiscard(String path) async {
    try {
      await discard(path);
    } catch (_) {}
  }

  bool _alive(int generation) => !_closed && generation == _generation;

  void _notify() {
    if (!_closed) notifyListeners();
  }

  @override
  void dispose() {
    _closed = true;
    _generation += 1;
    final jobs = <_ShareJob>[
      ..._queue,
      ?_failed,
      ?_active,
    ];
    _queue.clear();
    _failed = null;
    _active = null;
    recognize = null;
    super.dispose();
    for (final job in jobs) {
      unawaited(_safeDiscard(job.path));
    }
    unawaited(() async {
      try {
        await cancelNative();
      } catch (_) {}
    }());
  }
}

class _ShareJob {
  _ShareJob(this.file, this.path);
  final SharedFile file;
  final String path;
}
