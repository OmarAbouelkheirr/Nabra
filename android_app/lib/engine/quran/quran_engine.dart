import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import 'quran_dataset.dart';
import 'quran_prediction.dart';
import 'quran_worker.dart';

class QuranEngine {
  SendPort? _worker;
  QuranDataset? _dataset;
  String modelVersion = 'quran-asr-small-1.0.0-int8';
  var _starting = false;
  var _ready = false;

  bool get isReady => _ready;
  QuranDataset? get dataset => _dataset;

  Future<void> start() async {
    if (_ready || _starting) return;
    _starting = true;
    try {
      final support = await getApplicationSupportDirectory();
      final manifestRaw = await rootBundle.loadString('assets/models/quran_asr/model_manifest.json');
      final manifest = jsonDecode(manifestRaw) as Map<String, dynamic>;
      final version = (manifest['version'] as String?) ?? '1.0.0-int8';
      final modelId = (manifest['model_id'] as String?) ?? 'Abdou/quran-asr-small';
      modelVersion = '$modelId@$version';

      final modelDir = Directory('${support.path}/quran_asr/$version');
      if (!modelDir.existsSync()) {
        modelDir.createSync(recursive: true);
      }

      final modelFile = await _materialize(
        'assets/models/quran_asr/model.int8.onnx',
        File('${modelDir.path}/model.int8.onnx'),
        expectedSize: (manifest['model_size_bytes'] as num?)?.toInt(),
      );
      final tokensFile = await _materialize(
        'assets/models/quran_asr/tokens.txt',
        File('${modelDir.path}/tokens.txt'),
        expectedSize: (manifest['tokens_size_bytes'] as num?)?.toInt(),
      );

      final quranMetaRaw = await rootBundle.loadString('assets/quran/source_metadata.json');
      final quranMeta = jsonDecode(quranMetaRaw) as Map<String, dynamic>;
      final quranVer = (quranMeta['source_version'] as String?) ?? 'v1';
      final quranDir = Directory('${support.path}/quran_data/$quranVer');
      if (!quranDir.existsSync()) {
        quranDir.createSync(recursive: true);
      }
      final quranFile = await _materialize(
        'assets/quran/quran.json',
        File('${quranDir.path}/quran.json'),
        expectedSize: (quranMeta['dataset_size_bytes'] as num?)?.toInt(),
      );

      // Load dataset in main isolate for fast canonical text lookup (e.g., History screen)
      _dataset = QuranDataset.parseJson(await quranFile.readAsString());

      final receive = ReceivePort();
      await Isolate.spawn(quranWorker, receive.sendPort);
      _worker = await receive.first as SendPort;

      await _call('init', [
        modelFile.path,
        tokensFile.path,
        quranFile.path,
        modelVersion,
      ]);
      _ready = true;
    } finally {
      _starting = false;
    }
  }

  /// Ensures only the lightweight Quran dataset is loaded (useful for History lookup
  /// even before or without ASR model initialization).
  Future<QuranDataset> ensureDataset() async {
    final existing = _dataset;
    if (existing != null) return existing;
    final raw = await rootBundle.loadString('assets/quran/quran.json');
    final parsed = QuranDataset.parseJson(raw);
    _dataset = parsed;
    return parsed;
  }

  Future<QuranPrediction> recognize(Float32List samples) async {
    final reply = await _call('recognize', [
      TransferableTypedData.fromList([samples]),
    ]);
    return QuranPrediction.fromMap(reply['prediction'] as Map);
  }

  Future<void> dispose() async {
    final worker = _worker;
    _worker = null;
    _ready = false;
    if (worker == null) return;
    try {
      final receive = ReceivePort();
      worker.send([receive.sendPort, 'dispose']);
      await receive.first.timeout(const Duration(seconds: 2));
    } catch (_) {}
  }

  Future<Map<dynamic, dynamic>> _call(String command, List<Object?> args) async {
    final worker = _worker;
    if (worker == null) {
      throw StateError('محرك التعرّف على الآيات غير جاهز بعد.');
    }
    final receive = ReceivePort();
    worker.send([receive.sendPort, command, ...args]);
    final reply = await receive.first as Map;
    if (reply['ok'] != true) {
      throw StateError('${reply['error']}');
    }
    return reply;
  }

  Future<File> _materialize(
    String asset,
    File destination, {
    int? expectedSize,
  }) async {
    if (destination.existsSync() &&
        expectedSize != null &&
        destination.lengthSync() == expectedSize) {
      return destination;
    }
    final data = await rootBundle.load(asset);
    final bytes = data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
    if (destination.existsSync() && destination.lengthSync() == bytes.length) {
      return destination;
    }
    final tmp = File('${destination.path}.tmp');
    await tmp.writeAsBytes(bytes, flush: true);
    if (destination.existsSync()) {
      await destination.delete();
    }
    await tmp.rename(destination.path);
    return destination;
  }
}
