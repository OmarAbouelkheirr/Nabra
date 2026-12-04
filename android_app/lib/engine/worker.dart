import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:sherpa_onnx/sherpa_onnx.dart';

import 'clip.dart';
import 'prediction.dart';
import 'svm_model.dart';

void reciterWorker(SendPort mainSend) {
  final inbox = ReceivePort();
  mainSend.send(inbox.sendPort);
  SvmModel? model;
  SpeakerEmbeddingExtractor? extractor;

  inbox.listen((message) {
    final reply = message[0] as SendPort;
    final command = message[1] as String;
    try {
      if (command == 'init') {
        initBindings();
        model = SvmModel.parse(Uint8List.fromList(File(message[2] as String).readAsBytesSync()));
        extractor = SpeakerEmbeddingExtractor(
          config: SpeakerEmbeddingExtractorConfig(
            model: message[3] as String,
            numThreads: 2,
            debug: false,
            provider: 'cpu',
          ),
        );
        reply.send({
          'ok': true,
          'names': model!.names,
          'unknown': model!.unknownLabel,
          'threshold': model!.threshold,
        });
        return;
      }
      if (command == 'predict') {
        final currentModel = model;
        final currentExtractor = extractor;
        if (currentModel == null || currentExtractor == null) {
          throw StateError('الموديل لسه ما تجهّزش.');
        }
        final bytes = (message[2] as TransferableTypedData).materialize().asUint8List();
        final aligned = Uint8List.fromList(bytes);
        final samples = aligned.buffer.asFloat32List();
        reply.send({'ok': true, 'prediction': _predict(currentExtractor, currentModel, samples)});
        return;
      }
      reply.send({'ok': false, 'error': 'أمر غير معروف.'});
    } catch (error) {
      reply.send({'ok': false, 'error': error.toString()});
    }
  });
}

Float32List _extractEmbedding(SpeakerEmbeddingExtractor extractor, Float32List samples) {
  final wave = normalizeForEncoder(samples);
  final stream = extractor.createStream();
  try {
    stream.acceptWaveform(samples: wave, sampleRate: sampleRate);
    stream.inputFinished();
    final raw = extractor.compute(stream);
    if (raw.isEmpty) {
      throw StateError('تعذّر استخراج البصمة الصوتية.');
    }
    return l2Normalize(raw);
  } finally {
    stream.free();
  }
}

Map<String, Object?> _predict(
  SpeakerEmbeddingExtractor extractor,
  SvmModel model,
  Float32List samples,
) {
  final started = DateTime.now();
  final prepared = prepareWindows(samples);
  final embeddings = <Float32List>[
    for (final window in prepared.windows) _extractEmbedding(extractor, window.samples),
  ];

  final List<SvmScore> ranked;
  if (prepared.mode == 'multi_window_long' && embeddings.length > 1) {
    // All windows are full 10s segments: average OvR decision scores across windows.
    final avgScores = Float64List(model.names.length);
    var totalWeight = 0.0;
    for (var i = 0; i < embeddings.length; i++) {
      final w = prepared.windows[i].weight;
      totalWeight += w;
      final scores = model.scoreAll(embeddings[i]);
      for (var c = 0; c < avgScores.length; c++) {
        avgScores[c] += scores[c] * w;
      }
    }
    for (var c = 0; c < avgScores.length; c++) {
      avgScores[c] /= totalWeight;
    }
    ranked = model.rankScores(avgScores);
  } else {
    // Weighted L2-normalized embedding fusion for mic clips (full clip + overlapping 6s sub-windows)
    // or single short clips.
    final dim = embeddings.first.length;
    final fused = Float32List(dim);
    var totalWeight = 0.0;
    for (var i = 0; i < embeddings.length; i++) {
      final w = prepared.windows[i].weight;
      totalWeight += w;
      final emb = embeddings[i];
      for (var d = 0; d < dim; d++) {
        fused[d] += (emb[d] * w).toDouble();
      }
    }
    for (var d = 0; d < dim; d++) {
      fused[d] = (fused[d] / totalWeight).toDouble();
    }
    ranked = model.rank(l2Normalize(fused));
  }

  final best = ranked.first;
  final known = best.value >= model.threshold;
  return {
    'name': known ? best.name : model.unknownLabel,
    'known': known,
    'score': best.value,
    'threshold': model.threshold,
    'top': [
      for (final item in ranked.take(3)) {'name': item.name, 'score': item.value},
    ],
    'original': prepared.originalDurationSec,
    'start': prepared.usedStartSec,
    'used': prepared.usedDurationSec,
    'windowCount': prepared.windows.length,
    'windowMode': prepared.mode,
    'elapsed': DateTime.now().difference(started).inMilliseconds,
  };
}

Prediction predictionFromMap(Map<dynamic, dynamic> raw) {
  final top = (raw['top'] as List).map((item) {
    final row = item as Map;
    return Candidate(row['name'] as String, (row['score'] as num).toDouble());
  }).toList();
  return Prediction(
    reciterName: raw['name'] as String,
    isKnown: raw['known'] as bool,
    rankingScore: (raw['score'] as num).toDouble(),
    threshold: (raw['threshold'] as num).toDouble(),
    top: top,
    originalDurationSec: (raw['original'] as num).toDouble(),
    usedStartSec: (raw['start'] as num).toDouble(),
    usedDurationSec: (raw['used'] as num).toDouble(),
    elapsedMs: raw['elapsed'] as int,
    windowCount: (raw['windowCount'] as int?) ?? 1,
    windowMode: (raw['windowMode'] as String?) ?? 'single_window',
  );
}
