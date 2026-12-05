import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../audio/device_audio.dart';
import '../engine/engine.dart';
import '../engine/quran/quran_engine.dart';
import '../engine/quran/quran_prediction.dart';
import '../engine/recognition_coordinator.dart';
import '../history/history_entry.dart';
import '../history/history_store.dart';
import '../share/share_bridge.dart';
import '../share/share_session.dart';
import '../share/shared_media.dart';
import '../user_message.dart';
import 'history_page.dart';
import 'reciters_page.dart';
import 'result_page.dart';
import 'share_chooser.dart';
import 'share_panel.dart';

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

enum _Phase { loading, ready, recording, analyzing, failed }

class _HomePageState extends State<HomePage> with WidgetsBindingObserver {
  final _engine = ReciterEngine();
  final _quranEngine = QuranEngine();
  late final RecognitionCoordinator _coordinator;
  final _history = RecognitionHistoryStore();
  late final ShareSessionController _share;
  var _reciterReady = false;
  var _quranReady = false;
  _Phase _phase = _Phase.loading;
  String _status = 'جاري تجهيز التطبيق...';
  String? _failure;
  double _level = 0;
  double _noiseFloorDb = -50.0;
  int _elapsedMs = 0;
  final _watch = Stopwatch();
  Timer? _timer;
  var _polling = false;
  var _closingRecording = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _coordinator = RecognitionCoordinator(
      recognizeReciter: (samples) async {
        if (!_reciterReady) throw StateError('محرك التعرّف على القارئ غير جاهز.');
        return _engine.identify(samples);
      },
      recognizeQuran: (samples) async {
        if (!_quranReady) {
          return const QuranPrediction(
            status: QuranRecognitionStatus.processingError,
            failureReason: 'quran_engine_unavailable',
          );
        }
        return _quranEngine.recognize(samples);
      },
    );
    _share = ShareSessionController(
      cache: (uri) async => (await DeviceAudio.cacheShared(uri)).path,
      decode: DeviceAudio.decode,
      discard: DeviceAudio.discardTemp,
      cancelNative: DeviceAudio.cancelDecode,
    );
    _share.recognize = _recognizeShared;
    _share.setHostBusy(true);
    _share.addListener(_onShareUi);
    unawaited(_history.load());
    unawaited(ShareBridge.bind(_onIncomingShare));
    _load();
  }

  @override
  void dispose() {
    _timer?.cancel();
    _watch.stop();
    WidgetsBinding.instance.removeObserver(this);
    if (_phase == _Phase.recording) {
      unawaited(DeviceAudio.cancelMic());
    }
    ShareBridge.unbind();
    _share.removeListener(_onShareUi);
    _share.dispose();
    _history.dispose();
    unawaited(_quranEngine.dispose());
    super.dispose();
  }

  void _onShareUi() {
    if (mounted) setState(() {});
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused && _phase == _Phase.recording) {
      unawaited(_cancelRecording());
    }
  }

  Future<void> _load() async {
    _share.setHostBusy(true);
    setState(() {
      _phase = _Phase.loading;
      _status = 'جاري تجهيز التطبيق...';
      _failure = null;
    });
    Object? reciterErr;
    try {
      await _engine.start();
      _reciterReady = true;
    } catch (error) {
      _reciterReady = false;
      reciterErr = error;
    }
    try {
      await _quranEngine.start();
      _quranReady = true;
    } catch (_) {
      _quranReady = false;
    }
    if (!mounted) return;
    if (!_reciterReady && !_quranReady) {
      setState(() {
        _phase = _Phase.failed;
        _failure = userFacingMessage(reciterErr ?? 'تعذّر تشغيل التطبيق.');
      });
      return;
    }
    setState(() => _phase = _Phase.ready);
    _share.setHostBusy(false);
  }

  bool get _canStart => _phase == _Phase.ready && !_share.isRunning && !_share.isHostBusy;

  Future<void> _record() async {
    if (!_canStart) return;
    _share.setHostBusy(true);
    try {
      await DeviceAudio.startMic();
    } catch (error) {
      _share.setHostBusy(false);
      if (!mounted) return;
      if (error is PlatformException) {
        _showMessage(
          error.message ?? 'تعذّر تشغيل الميكروفون.',
          openSettings: error.code == 'permission',
          icon: error.code == 'permission' ? Icons.mic_off_rounded : Icons.error_outline_rounded,
        );
      } else {
        _showMessage(userFacingMessage(error));
      }
      return;
    }
    _watch
      ..reset()
      ..start();
    _noiseFloorDb = -50.0;
    setState(() {
      _phase = _Phase.recording;
      _elapsedMs = 0;
      _level = 0;
    });
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(milliseconds: 45), (_) => _onTick());
  }

  Future<void> _onTick() async {
    if (_phase != _Phase.recording || _polling) return;
    _polling = true;
    try {
      final rawRms = await DeviceAudio.micLevel();
      if (!mounted || _phase != _Phase.recording) return;
      final next = _watch.elapsedMilliseconds;
      final voiceLevel = _mapVoiceLevel(rawRms);
      setState(() {
        _level = voiceLevel;
        _elapsedMs = next;
      });
      if (next >= 10000) {
        await _finishRecording();
      }
    } finally {
      _polling = false;
    }
  }

  double _mapVoiceLevel(double rawRms) {
    final db = 20.0 * (math.log(math.max(rawRms, 1e-5)) / math.ln10);
    if (db < _noiseFloorDb) {
      _noiseFloorDb = _noiseFloorDb * 0.60 + db * 0.40;
    } else if (db < _noiseFloorDb + 5.0) {
      _noiseFloorDb = _noiseFloorDb * 0.90 + db * 0.10;
    }
    _noiseFloorDb = _noiseFloorDb.clamp(-62.0, -34.0);

    final gateDb = math.max(_noiseFloorDb + 6.0, -46.0);
    if (db <= gateDb) return 0.0;

    final span = ((db - gateDb) / 24.0).clamp(0.0, 1.0);
    return math.pow(span, 0.78).toDouble();
  }

  Future<void> _finishRecording() async {
    if (_closingRecording) return;
    _closingRecording = true;
    try {
      _timer?.cancel();
      _watch.stop();
      if (_elapsedMs < 1500) {
        await DeviceAudio.cancelMic();
        if (!mounted) return;
        setState(() => _phase = _Phase.ready);
        _showMessage('المقطع قصير جدًا. سجّل 10 ثواني.', icon: Icons.timer_outlined);
        return;
      }
      setState(() {
        _phase = _Phase.analyzing;
        _status = msgRecognizingReciter;
      });
      final samples = await DeviceAudio.stopMic();
      await _identify(samples, source: RecognitionSource.microphone);
    } catch (error) {
      if (!mounted) return;
      setState(() => _phase = _Phase.ready);
      _showMessage(userFacingMessage(error));
    } finally {
      _closingRecording = false;
      _share.setHostBusy(false);
    }
  }

  Future<void> _cancelRecording() async {
    _timer?.cancel();
    _watch.stop();
    await DeviceAudio.cancelMic();
    if (!mounted) return;
    setState(() => _phase = _Phase.ready);
    _share.setHostBusy(false);
  }

  Future<void> _upload() async {
    if (!_canStart) return;
    _share.setHostBusy(true);
    try {
      final picked = await DeviceAudio.pick();
      if (picked == null || !mounted) return;
      setState(() {
        _phase = _Phase.analyzing;
        _status = 'بنقرأ الملف الصوتي...';
      });
      final samples = await DeviceAudio.decode(picked.uri);
      if (!mounted) return;
      setState(() => _status = msgRecognizingReciter);
      await _identify(
        samples,
        source: RecognitionSource.importedFile,
        fileName: picked.name,
      );
    } catch (error) {
      if (!mounted) return;
      setState(() => _phase = _Phase.ready);
      _showMessage(userFacingMessage(error));
    } finally {
      _share.setHostBusy(false);
    }
  }

  Future<void> _recognizeShared(Float32List samples, SharedFile file, int generation) {
    return _identify(
      samples,
      source: RecognitionSource.sharedFile,
      fileName: file.displayName,
      shareGeneration: generation,
    );
  }

  Future<void> _identify(
    Float32List samples, {
    required RecognitionSource source,
    String? fileName,
    int? shareGeneration,
  }) async {
    if (shareGeneration != null && !_share.isCurrent(shareGeneration)) return;
    final attemptKey = '${source.name}-${DateTime.now().microsecondsSinceEpoch}-${fileName ?? ''}';

    final unified = await _coordinator.run(
      samples,
      isCancelled: () => shareGeneration != null && !_share.isCurrent(shareGeneration),
      onStage: (stage) {
        if (!mounted || shareGeneration != null) return;
        final nextStatus = switch (stage) {
          CoordinatorStage.recognizingReciter => msgRecognizingReciter,
          CoordinatorStage.recognizingQuran => msgRecognizingQuran,
          CoordinatorStage.preparingResult => msgPreparingResult,
        };
        setState(() => _status = nextStatus);
      },
    );
    if (unified == null) return;
    if (shareGeneration != null && !_share.isCurrent(shareGeneration)) return;

    final prediction = unified.reciterPrediction;
    final quranPrediction = unified.quranPrediction;

    if (prediction == null && (quranPrediction == null || !quranPrediction.hasPassage)) {
      final err = unified.reciterError ?? unified.quranError ?? msgGeneric;
      if (shareGeneration != null) throw StateError(err);
      if (!mounted) return;
      setState(() => _phase = _Phase.ready);
      _showMessage(userFacingMessage(err));
      return;
    }

    if (prediction != null) {
      try {
        await _history.record(
          prediction: prediction,
          quranPrediction: quranPrediction,
          source: source,
          fileName: fileName,
          attemptKey: attemptKey,
        );
      } catch (_) {
        // Keep the result visible even if local history cannot be written.
      }
    }
    if (!mounted) return;
    if (shareGeneration != null && !_share.isCurrent(shareGeneration)) return;
    setState(() => _phase = _Phase.ready);
    final navigator = Navigator.of(context);
    if (source == RecognitionSource.sharedFile && navigator.canPop()) {
      navigator.popUntil((route) => route.isFirst);
    }
    await navigator.push(
      MaterialPageRoute(
        builder: (_) => ResultPage(
          prediction: prediction,
          quranPrediction: quranPrediction,
        ),
      ),
    );
  }

  void _onIncomingShare(Map<String, dynamic> raw) {
    unawaited(_handleIncomingShare(raw));
  }

  Future<void> _handleIncomingShare(Map<String, dynamic> raw) async {
    if (!mounted) return;
    final decision = inspectShare(SharePayload.parse(raw));
    final navigator = Navigator.of(context);
    if (navigator.canPop()) {
      navigator.popUntil((route) => route.isFirst);
    }
    if (!mounted) return;
    switch (decision) {
      case ShareReject(:final message):
        _showMessage(message, icon: Icons.error_outline_rounded);
      case ShareChoose(:final files):
        final chosen = await showSharedFileChooser(context, files);
        if (!mounted || chosen == null) return;
        final single = inspectFile(chosen);
        if (single is ShareReject) {
          _showMessage(single.message, icon: Icons.error_outline_rounded);
          return;
        }
        if (single is ShareAccept) await _presentShare(single.file);
      case ShareAccept(:final file):
        await _presentShare(file);
    }
  }

  Future<void> _presentShare(SharedFile file) async {
    final result = await _share.submit(file);
    if (!mounted) return;
    if (result.kind == ShareSubmitKind.deferred) {
      _showMessage(_deferredShareMessage(), icon: Icons.schedule_rounded);
    } else if (result.kind == ShareSubmitKind.failed && _share.stage != ShareStage.failed) {
      _showMessage(result.message ?? msgGeneric, icon: Icons.error_outline_rounded);
    }
  }

  String _deferredShareMessage() {
    if (_phase == _Phase.loading) return msgDeferredLoading;
    if (_phase == _Phase.failed) return msgDeferredEngine;
    return msgDeferredBusy;
  }

  Future<void> _cancelShare({required bool announce}) async {
    final cancelled = await _share.cancel();
    if (!mounted) return;
    if (announce && cancelled) {
      _showMessage(msgShareCancelled, icon: Icons.info_outline_rounded);
    }
  }

  void _openHistory() {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => HistoryPage(
          store: _history,
          quranDataset: _quranEngine.dataset,
        ),
      ),
    );
  }

  void _showMessage(
    String message, {
    bool openSettings = false,
    IconData icon = Icons.info_outline_rounded,
  }) {
    final clean = userFacingMessage(message);
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final fg = isDark ? scheme.onSurface : scheme.onInverseSurface;
    final iconBg = isDark
        ? scheme.errorContainer.withValues(alpha: 0.75)
        : scheme.primaryContainer.withValues(alpha: 0.25);
    final iconColor = isDark ? scheme.onErrorContainer : scheme.inversePrimary;

    final messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        duration: Duration(seconds: openSettings ? 5 : 3),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        content: Row(
          children: [
            Container(
              width: 34,
              height: 34,
              decoration: BoxDecoration(
                color: iconBg,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Icon(icon, size: 18, color: iconColor),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                clean,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontFamily: 'Cairo',
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                  color: fg,
                  height: 1.35,
                ),
              ),
            ),
            if (openSettings) ...[
              const SizedBox(width: 8),
              FilledButton.tonal(
                style: FilledButton.styleFrom(
                  minimumSize: const Size(0, 36),
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                  textStyle: const TextStyle(
                    fontFamily: 'Cairo',
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                onPressed: () {
                  messenger.hideCurrentSnackBar();
                  DeviceAudio.openSettings();
                },
                child: const Text('الإعدادات'),
              ),
            ],
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final busy = _phase == _Phase.loading || _phase == _Phase.analyzing || _phase == _Phase.recording;
    final shareOpen = _share.stage != ShareStage.idle;
    final blockBack = _share.isRunning || _share.stage == ShareStage.failed;

    return PopScope(
      canPop: !blockBack,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) unawaited(_cancelShare(announce: _share.isRunning));
      },
      child: Scaffold(
      appBar: AppBar(
        title: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: Image.asset(
                'assets/images/nabra_icon.png',
                width: 34,
                height: 34,
                fit: BoxFit.cover,
              ),
            ),
            const SizedBox(width: 10),
            const Text('نبرة'),
          ],
        ),
        actions: [
          IconButton(
            tooltip: 'السجل',
            onPressed: _openHistory,
            icon: const Icon(Icons.history_rounded),
          ),
          Padding(
            padding: const EdgeInsetsDirectional.only(end: 8),
            child: TextButton.icon(
              onPressed: _engine.names.isEmpty
                  ? null
                  : () {
                      Navigator.of(context).push(
                        MaterialPageRoute(builder: (_) => RecitersPage(names: _engine.names)),
                      );
                    },
              icon: const Icon(Icons.groups_rounded, size: 20),
              label: Text(
                _engine.names.isEmpty ? 'القرّاء' : 'القرّاء (${_engine.names.length})',
              ),
            ),
          ),
        ],
      ),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 12, 24, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_phase == _Phase.failed) ...[
                const Spacer(),
                Container(
                  padding: const EdgeInsets.all(20),
                  decoration: BoxDecoration(
                    color: scheme.errorContainer.withValues(alpha: 0.4),
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(color: scheme.error.withValues(alpha: 0.3)),
                  ),
                  child: Column(
                    children: [
                      Icon(Icons.error_outline_rounded, size: 42, color: scheme.error),
                      const SizedBox(height: 12),
                      Text(
                        _failure ?? 'تعذّر تشغيل التطبيق.',
                        textAlign: TextAlign.center,
                        style: text.bodyLarge,
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 20),
                FilledButton.icon(
                  onPressed: _load,
                  icon: const Icon(Icons.refresh_rounded),
                  label: const Text('إعادة المحاولة'),
                ),
                const Spacer(),
              ] else if (_phase == _Phase.recording)
                _RecordingPanel(
                  elapsedMs: _elapsedMs,
                  level: _level,
                  onStop: () => unawaited(_finishRecording()),
                  onCancel: () => unawaited(_cancelRecording()),
                )
              else if (shareOpen)
                Expanded(
                  child: ShareFlowBody(
                    session: _share,
                    onCancel: () => unawaited(_cancelShare(announce: _share.isRunning)),
                    onRetry: () => unawaited(_share.retry()),
                  ),
                )
              else ...[
                const Spacer(),
                Center(
                  child: Container(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(32),
                      border: Border.all(
                        color: scheme.tertiary.withValues(alpha: 0.32),
                        width: 1.5,
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: scheme.primary.withValues(alpha: 0.2),
                          blurRadius: 28,
                          offset: const Offset(0, 12),
                        ),
                      ],
                    ),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(30),
                      child: Image.asset(
                        'assets/images/nabra_icon.png',
                        width: 124,
                        height: 124,
                        fit: BoxFit.cover,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 24),
                Text(
                  'نبرة',
                  textAlign: TextAlign.center,
                  style: text.headlineSmall?.copyWith(fontWeight: FontWeight.w800),
                ),
                const SizedBox(height: 8),
                Text(
                  'تعرّف على القارئ والسورة والآية — سجّل 10 ثواني من التلاوة، أو ارفع ملفًا صوتيًا، أو شاركه من أي تطبيق. التعرّف يتم بالكامل على جهازك بدون إنترنت.',
                  textAlign: TextAlign.center,
                  style: text.bodyMedium?.copyWith(
                    height: 1.65,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 24),
                if (_phase == _Phase.loading || _phase == _Phase.analyzing) ...[
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                    decoration: BoxDecoration(
                      color: scheme.surfaceContainerLow,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.35)),
                    ),
                    child: Column(
                      children: [
                        Semantics(
                          liveRegion: true,
                          child: Text(
                            _status,
                            textAlign: TextAlign.center,
                            style: text.titleSmall?.copyWith(fontWeight: FontWeight.w700),
                          ),
                        ),
                        const SizedBox(height: 12),
                        ClipRRect(
                          borderRadius: BorderRadius.circular(999),
                          child: const LinearProgressIndicator(minHeight: 6),
                        ),
                      ],
                    ),
                  ),
                ],
                const Spacer(),
                FilledButton.icon(
                  onPressed: busy || !_canStart ? null : () => unawaited(_record()),
                  icon: const Icon(Icons.mic_rounded),
                  label: const Text('تسجيل 10 ثواني'),
                ),
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  onPressed: busy || !_canStart ? null : () => unawaited(_upload()),
                  icon: const Icon(Icons.audio_file_rounded),
                  label: const Text('رفع ملف صوتي'),
                ),
              ],
            ],
          ),
        ),
      ),
    ),
    );
  }
}

class _RecordingPanel extends StatelessWidget {
  const _RecordingPanel({
    required this.elapsedMs,
    required this.level,
    required this.onStop,
    required this.onCancel,
  });

  final int elapsedMs;
  final double level;
  final VoidCallback onStop;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: Column(
        children: [
          const Spacer(),
          _VoiceCountdownCircle(
            elapsedMs: elapsedMs,
            level: level,
          ),
          const Spacer(),
          FilledButton.icon(
            onPressed: onStop,
            icon: const Icon(Icons.stop_rounded),
            label: const Text('إيقاف وتحليل الآن'),
          ),
          const SizedBox(height: 8),
          TextButton(onPressed: onCancel, child: const Text('إلغاء التسجيل')),
        ],
      ),
    );
  }
}

class _VoiceCountdownCircle extends StatefulWidget {
  const _VoiceCountdownCircle({
    required this.elapsedMs,
    required this.level,
  });

  final int elapsedMs;
  final double level;

  @override
  State<_VoiceCountdownCircle> createState() => _VoiceCountdownCircleState();
}

class _VoiceCountdownCircleState extends State<_VoiceCountdownCircle>
    with SingleTickerProviderStateMixin {
  late final Ticker _ticker;
  Duration _lastTick = Duration.zero;
  double _smoothLevel = 0.0;
  double _phase1 = 0.0;
  double _phase2 = 0.0;

  @override
  void initState() {
    super.initState();
    _ticker = createTicker(_onFrame)..start();
  }

  void _onFrame(Duration elapsed) {
    final rawDt = _lastTick == Duration.zero
        ? 0.016
        : (elapsed - _lastTick).inMicroseconds / 1e6;
    _lastTick = elapsed;
    final dt = rawDt.clamp(0.0, 0.05);

    final target = widget.level;
    final prevLevel = _smoothLevel;
    if (target > _smoothLevel) {
      _smoothLevel += (target - _smoothLevel) * math.min(1.0, dt * 20.0);
    } else {
      _smoothLevel += (target - _smoothLevel) * math.min(1.0, dt * 8.0);
      if (_smoothLevel < 0.004 && target == 0.0) {
        _smoothLevel = 0.0;
      }
    }

    if (_smoothLevel > 0.0) {
      _phase1 = (_phase1 + dt * (1.8 + 4.8 * _smoothLevel)) % (math.pi * 200);
      _phase2 = (_phase2 - dt * (1.4 + 3.9 * _smoothLevel)) % (math.pi * 200);
    }

    if (_smoothLevel > 0.0 || prevLevel != _smoothLevel) {
      setState(() {});
    }
  }

  @override
  void dispose() {
    _ticker.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);

    final remaining = (10 - widget.elapsedMs / 1000).clamp(0.0, 10.0);
    final progress = (widget.elapsedMs / 10000).clamp(0.0, 1.0);
    final activeVoice = _smoothLevel > 0.04;

    const stageSize = 296.0;
    const circleSize = 200.0;

    return RepaintBoundary(
      child: SizedBox(
        width: stageSize,
        height: stageSize,
        child: Stack(
          alignment: Alignment.center,
          children: [
            if (_smoothLevel > 0.0)
              SizedBox.expand(
                child: CustomPaint(
                  painter: _TelegramBlobPainter(
                    level: _smoothLevel,
                    phase1: _phase1,
                    phase2: _phase2,
                    color: scheme.primary,
                    isDark: isDark,
                    reduceMotion: reduceMotion,
                    baseRadius: circleSize / 2 - 2,
                  ),
                ),
              ),
            Container(
              width: circleSize,
              height: circleSize,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: scheme.surfaceContainerLow,
                boxShadow: [
                  BoxShadow(
                    color: scheme.primary.withValues(
                      alpha: (isDark ? 0.16 : 0.10) * _smoothLevel,
                    ),
                    blurRadius: 28,
                    spreadRadius: 2,
                  ),
                ],
              ),
            ),
            SizedBox(
              width: circleSize,
              height: circleSize,
              child: CircularProgressIndicator(
                value: progress,
                strokeWidth: 8.5,
                strokeCap: StrokeCap.round,
                backgroundColor: scheme.surfaceContainerHighest,
              ),
            ),
            Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                AnimatedContainer(
                  duration: const Duration(milliseconds: 160),
                  curve: Curves.easeOutCubic,
                  width: 32,
                  height: 32,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: activeVoice
                        ? scheme.primary.withValues(alpha: isDark ? 0.18 : 0.12)
                        : Colors.transparent,
                  ),
                  child: Icon(
                    Icons.mic_rounded,
                    size: 19,
                    color: activeVoice
                        ? scheme.primary
                        : scheme.onSurfaceVariant.withValues(alpha: 0.45),
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  remaining.ceil().toString(),
                  style: text.displayMedium?.copyWith(
                    fontWeight: FontWeight.w800,
                    height: 1.05,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  'ثانية متبقية',
                  style: text.labelLarge?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _TelegramBlobPainter extends CustomPainter {
  const _TelegramBlobPainter({
    required this.level,
    required this.phase1,
    required this.phase2,
    required this.color,
    required this.isDark,
    required this.reduceMotion,
    required this.baseRadius,
  });

  final double level;
  final double phase1;
  final double phase2;
  final Color color;
  final bool isDark;
  final bool reduceMotion;
  final double baseRadius;

  @override
  void paint(Canvas canvas, Size size) {
    if (level <= 0.0) return;

    final center = size.center(Offset.zero);
    final visibility = (level / 0.06).clamp(0.0, 1.0);

    if (reduceMotion) {
      final ringPaint = Paint()
        ..color = color.withValues(alpha: (isDark ? 0.24 : 0.18) * visibility)
        ..style = PaintingStyle.fill;
      canvas.drawCircle(center, baseRadius + 24.0 * level, ringPaint);
      return;
    }

    // Soft ambient radial glow behind the liquid waves
    final glowRadius = baseRadius + 16.0 + 36.0 * level;
    final glowPaint = Paint()
      ..shader = RadialGradient(
        colors: [
          color.withValues(alpha: (isDark ? 0.22 : 0.14) * level),
          color.withValues(alpha: 0.0),
        ],
        stops: const [0.55, 1.0],
      ).createShader(Rect.fromCircle(center: center, radius: glowRadius));
    canvas.drawCircle(center, glowRadius, glowPaint);

    // Outer liquid wave blob (softer, reaches further on louder syllables)
    final outerPath = _buildBlobPath(
      center: center,
      pointsCount: 8,
      rotation: phase1 * 0.16,
      waveAt: (angle) =>
          0.50 +
          0.25 * math.sin(2 * angle + phase1 * 1.3) +
          0.15 * math.cos(3 * angle - phase1 * 1.7) +
          0.10 * math.sin(4 * angle + phase1 * 2.3),
      minExpand: 11.0 * level,
      maxExpand: 44.0 * level,
    );
    final outerPaint = Paint()
      ..color = color.withValues(
        alpha: ((isDark ? 0.16 : 0.13) + 0.08 * level) * visibility,
      )
      ..style = PaintingStyle.fill
      ..isAntiAlias = true;
    canvas.drawPath(outerPath, outerPaint);

    // Inner counter-flowing liquid blob (richer tone, signature Telegram depth)
    final innerPath = _buildBlobPath(
      center: center,
      pointsCount: 8,
      rotation: phase2 * 0.21,
      waveAt: (angle) =>
          0.50 +
          0.26 * math.cos(2 * angle - phase2 * 1.5) +
          0.14 * math.sin(3 * angle + phase2 * 1.9) +
          0.10 * math.cos(5 * angle - phase2 * 2.1),
      minExpand: 7.0 * level,
      maxExpand: 27.0 * level,
    );
    final innerPaint = Paint()
      ..color = color.withValues(
        alpha: ((isDark ? 0.30 : 0.23) + 0.12 * level) * visibility,
      )
      ..style = PaintingStyle.fill
      ..isAntiAlias = true;
    canvas.drawPath(innerPath, innerPaint);
  }

  Path _buildBlobPath({
    required Offset center,
    required int pointsCount,
    required double rotation,
    required double Function(double angle) waveAt,
    required double minExpand,
    required double maxExpand,
  }) {
    final pts = List<Offset>.generate(pointsCount, (i) {
      final angle = (2 * math.pi * i / pointsCount) + rotation;
      final wave = waveAt(angle).clamp(0.0, 1.0);
      final r = baseRadius + minExpand + (maxExpand - minExpand) * wave;
      return Offset(
        center.dx + r * math.cos(angle),
        center.dy + r * math.sin(angle),
      );
    });

    final path = Path()..moveTo(pts[0].dx, pts[0].dy);
    const tension = 1.0 / 6.0;
    for (var i = 0; i < pointsCount; i++) {
      final p0 = pts[(i - 1 + pointsCount) % pointsCount];
      final p1 = pts[i];
      final p2 = pts[(i + 1) % pointsCount];
      final p3 = pts[(i + 2) % pointsCount];

      final cp1 = Offset(
        p1.dx + (p2.dx - p0.dx) * tension,
        p1.dy + (p2.dy - p0.dy) * tension,
      );
      final cp2 = Offset(
        p2.dx - (p3.dx - p1.dx) * tension,
        p2.dy - (p3.dy - p1.dy) * tension,
      );
      path.cubicTo(cp1.dx, cp1.dy, cp2.dx, cp2.dy, p2.dx, p2.dy);
    }
    path.close();
    return path;
  }

  @override
  bool shouldRepaint(covariant _TelegramBlobPainter oldDelegate) {
    return oldDelegate.level != level ||
        oldDelegate.phase1 != phase1 ||
        oldDelegate.phase2 != phase2 ||
        oldDelegate.color != color ||
        oldDelegate.reduceMotion != reduceMotion;
  }
}
