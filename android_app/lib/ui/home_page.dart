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
      _status = 'تجهيز الموديل على الجهاز';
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
      _showMessage(error.message ?? 'تعذّر تشغيل الميكروفون.', openSettings: error.code == 'permission');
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
      _showMessage('المقطع قصير جدًا. سجّل 10 ثواني.');
      return;
    }
    setState(() {
      _phase = _Phase.analyzing;
      _status = 'بنحلّل التسجيل';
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
      _status = 'بنقرأ الملف';
    });
    try {
      final samples = await DeviceAudio.decode(path);
      if (!mounted) return;
      setState(() => _status = 'بنحلّل المقطع');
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
      await Navigator.of(context).push(MaterialPageRoute(builder: (_) => ResultPage(prediction: prediction)));
    } catch (error) {
      if (!mounted) return;
      setState(() => _phase = _Phase.ready);
      _showMessage('$error');
    }
  }

  void _showMessage(String message, {bool openSettings = false}) {
    final messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        content: Text(message.replaceFirst('StateError: ', '').replaceFirst('Exception: ', '')),
        action: openSettings
            ? SnackBarAction(label: 'الإعدادات', onPressed: DeviceAudio.openSettings)
            : null,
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
            const Text('مين القارئ؟'),
          ],
        ),
        actions: [
          IconButton(
            tooltip: 'القرّاء المعروفون',
            onPressed: _engine.names.isEmpty
                ? null
                : () {
                    Navigator.of(context).push(
                      MaterialPageRoute(builder: (_) => RecitersPage(names: _engine.names)),
                    );
                  },
            icon: const Icon(Icons.groups_outlined),
          ),
        ],
      ),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'تعرّف على القارئ من 10 ثواني، والتسجيل والملف بيتحلّلوا على الجهاز من غير نت.',
                style: text.bodyLarge?.copyWith(height: 1.55, color: scheme.onSurfaceVariant),
              ),
              const SizedBox(height: 20),
              if (_phase == _Phase.failed) ...[
                Text(_failure ?? 'تعذّر تجهيز الموديل.', style: text.bodyLarge),
                const SizedBox(height: 16),
                FilledButton(onPressed: _load, child: const Text('إعادة المحاولة')),
              ] else if (_phase == _Phase.recording)
                _RecordingPanel(
                  elapsedMs: _elapsedMs,
                  level: _level,
                  onStop: _finishRecording,
                  onCancel: _cancelRecording,
                )
              else ...[
                const Spacer(),
                if (_phase == _Phase.loading || _phase == _Phase.analyzing) ...[
                  Center(
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(28),
                      child: Image.asset(
                        'assets/images/nabra_icon.png',
                        width: 108,
                        height: 108,
                        fit: BoxFit.cover,
                      ),
                    ),
                  ),
                  const SizedBox(height: 24),
                  Text(_status, textAlign: TextAlign.center, style: text.titleMedium),
                  const SizedBox(height: 16),
                  const LinearProgressIndicator(),
                  const Spacer(),
                ] else ...[
                  Center(
                    child: Container(
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(32),
                        boxShadow: [
                          BoxShadow(
                            color: scheme.primary.withValues(alpha: 0.22),
                            blurRadius: 24,
                            offset: const Offset(0, 10),
                          ),
                        ],
                      ),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(32),
                        child: Image.asset(
                          'assets/images/nabra_icon.png',
                          width: 132,
                          height: 132,
                          fit: BoxFit.cover,
                        ),
                      ),
                    ),
                  ),
                  const Spacer(),
                ],
                FilledButton.icon(
                  onPressed: busy ? null : _record,
                  icon: const Icon(Icons.mic_none),
                  label: const Text('تسجيل 10 ثواني'),
                ),
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  onPressed: busy ? null : _upload,
                  icon: const Icon(Icons.audio_file_outlined),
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
                CircularProgressIndicator(
                  value: progress,
                  strokeWidth: 8,
                  backgroundColor: scheme.surfaceContainerHighest,
                ),
                Text(
                  remaining.ceil().toString(),
                  style: text.displayMedium?.copyWith(fontWeight: FontWeight.w700),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          Text('ثواني متبقية', style: text.titleMedium),
          const SizedBox(height: 28),
          if (!reduceMotion)
            SizedBox(
              height: 48,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  for (var i = 0; i < 24; i++)
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 2),
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 120),
                          height: 8 + 40 * level * (0.35 + ((i * 17) % 10) / 10),
                          decoration: BoxDecoration(
                            color: scheme.primary,
                            borderRadius: BorderRadius.circular(4),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          const Spacer(),
          FilledButton(onPressed: onStop, child: const Text('إيقاف وتحليل')),
          TextButton(onPressed: onCancel, child: const Text('إلغاء')),
        ],
      ),
    );
  }
}
