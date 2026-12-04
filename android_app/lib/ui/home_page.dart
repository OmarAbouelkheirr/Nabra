import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../audio/device_audio.dart';
import '../engine/engine.dart';
import 'reciters_page.dart';
import 'result_page.dart';

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

enum _Phase { loading, ready, recording, analyzing, failed }

class _HomePageState extends State<HomePage> with WidgetsBindingObserver {
  final _engine = ReciterEngine();
  _Phase _phase = _Phase.loading;
  String _status = 'تجهيز الموديل على الجهاز';
  String? _failure;
  double _level = 0;
  int _elapsedMs = 0;
  Timer? _timer;
  var _polling = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _load();
  }

  @override
  void dispose() {
    _timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    if (_phase == _Phase.recording) {
      DeviceAudio.cancelMic();
    }
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused && _phase == _Phase.recording) {
      _cancelRecording();
    }
  }

  Future<void> _load() async {
    setState(() {
      _phase = _Phase.loading;
      _status = 'تجهيز الموديل على الجهاز...';
      _failure = null;
    });
    try {
      await _engine.start();
      if (!mounted) return;
      setState(() => _phase = _Phase.ready);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _phase = _Phase.failed;
        _failure = '$error';
      });
    }
  }

  Future<void> _record() async {
    try {
      await DeviceAudio.startMic();
    } on PlatformException catch (error) {
      _showMessage(
        error.message ?? 'تعذّر تشغيل الميكروفون.',
        openSettings: error.code == 'permission',
        icon: error.code == 'permission' ? Icons.mic_off_rounded : Icons.error_outline_rounded,
      );
      return;
    }
    setState(() {
      _phase = _Phase.recording;
      _elapsedMs = 0;
      _level = 0;
    });
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(milliseconds: 100), (_) => _onTick());
  }

  Future<void> _onTick() async {
    if (_phase != _Phase.recording || _polling) return;
    _polling = true;
    try {
      final level = await DeviceAudio.micLevel();
      if (!mounted || _phase != _Phase.recording) return;
      final next = _elapsedMs + 100;
      setState(() {
        _level = level.clamp(0, 1);
        _elapsedMs = next;
      });
      if (next >= 10000) {
        await _finishRecording();
      }
    } finally {
      _polling = false;
    }
  }

  Future<void> _finishRecording() async {
    _timer?.cancel();
    if (_elapsedMs < 1500) {
      await DeviceAudio.cancelMic();
      if (!mounted) return;
      setState(() => _phase = _Phase.ready);
      _showMessage('المقطع قصير جدًا. سجّل 10 ثواني.', icon: Icons.timer_outlined);
      return;
    }
    setState(() {
      _phase = _Phase.analyzing;
      _status = 'بنحلّل التسجيل...';
    });
    try {
      final samples = await DeviceAudio.stopMic();
      await _identify(samples);
    } catch (error) {
      if (!mounted) return;
      setState(() => _phase = _Phase.ready);
      _showMessage('$error');
    }
  }

  Future<void> _cancelRecording() async {
    _timer?.cancel();
    await DeviceAudio.cancelMic();
    if (!mounted) return;
    setState(() => _phase = _Phase.ready);
  }

  Future<void> _upload() async {
    final path = await DeviceAudio.pick();
    if (path == null) return;
    setState(() {
      _phase = _Phase.analyzing;
      _status = 'بنقرأ الملف الصوتي...';
    });
    try {
      final samples = await DeviceAudio.decode(path);
      if (!mounted) return;
      setState(() => _status = 'بنحلّل البصمة الصوتية...');
      await _identify(samples);
    } catch (error) {
      if (!mounted) return;
      setState(() => _phase = _Phase.ready);
      _showMessage('$error');
    }
  }

  Future<void> _identify(Float32List samples) async {
    try {
      final prediction = await _engine.identify(samples);
      if (!mounted) return;
      setState(() => _phase = _Phase.ready);
      await Navigator.of(context).push(
        MaterialPageRoute(builder: (_) => ResultPage(prediction: prediction)),
      );
    } catch (error) {
      if (!mounted) return;
      setState(() => _phase = _Phase.ready);
      _showMessage('$error');
    }
  }

  void _showMessage(
    String message, {
    bool openSettings = false,
    IconData icon = Icons.info_outline_rounded,
  }) {
    final clean = message
        .replaceFirst('StateError: ', '')
        .replaceFirst('Exception: ', '')
        .trim();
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

    return Scaffold(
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
            const Text('نَبرة'),
          ],
        ),
        actions: [
          Padding(
            padding: const EdgeInsetsDirectional.only(end: 12),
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
                        _failure ?? 'تعذّر تجهيز الموديل.',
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
                  onStop: _finishRecording,
                  onCancel: _cancelRecording,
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
                  'مين القارئ؟',
                  textAlign: TextAlign.center,
                  style: text.headlineSmall?.copyWith(fontWeight: FontWeight.w800),
                ),
                const SizedBox(height: 8),
                Text(
                  'سجّل 10 ثواني من التلاوة أو ارفع ملف صوتي، والتعرّف بيتم بالكامل على جهازك بدون إنترنت.',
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
                        Text(
                          _status,
                          textAlign: TextAlign.center,
                          style: text.titleSmall?.copyWith(fontWeight: FontWeight.w700),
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
                  onPressed: busy ? null : _record,
                  icon: const Icon(Icons.mic_rounded),
                  label: const Text('تسجيل 10 ثواني'),
                ),
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  onPressed: busy ? null : _upload,
                  icon: const Icon(Icons.audio_file_rounded),
                  label: const Text('رفع ملف صوتي'),
                ),
              ],
            ],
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
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final remaining = (10 - elapsedMs / 1000).clamp(0, 10);
    final progress = (elapsedMs / 10000).clamp(0, 1).toDouble();
    final reduceMotion = MediaQuery.disableAnimationsOf(context);

    return Expanded(
      child: Column(
        children: [
          const Spacer(),
          SizedBox(
            width: 196,
            height: 196,
            child: Stack(
              alignment: Alignment.center,
              children: [
                SizedBox.expand(
                  child: CircularProgressIndicator(
                    value: progress,
                    strokeWidth: 9,
                    strokeCap: StrokeCap.round,
                    backgroundColor: scheme.surfaceContainerHighest,
                  ),
                ),
                Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      remaining.ceil().toString(),
                      style: text.displayMedium?.copyWith(
                        fontWeight: FontWeight.w800,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                    Text(
                      'ثانية متبقية',
                      style: text.labelLarge?.copyWith(color: scheme.onSurfaceVariant),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 28),
          if (!reduceMotion)
            SizedBox(
              height: 52,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  for (var i = 0; i < 24; i++)
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 2),
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 110),
                          height: 10 + 42 * level * (0.35 + ((i * 17) % 10) / 10),
                          decoration: BoxDecoration(
                            color: scheme.primary,
                            borderRadius: BorderRadius.circular(999),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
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
