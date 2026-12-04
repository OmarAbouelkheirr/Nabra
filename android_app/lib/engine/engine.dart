import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import 'prediction.dart';
import 'worker.dart';

class ReciterEngine {
  SendPort? _worker;
  List<String> names = const [];
  String unknownLabel = 'القارئ غير معروف';
  double threshold = 0;

  Future<void> start() async {
    final support = await getApplicationSupportDirectory();
    final encoder = await _materialize('assets/models/campplus.onnx', File('${support.path}/campplus.onnx'));
    final svm = await _materialize('assets/models/svm_ovr.bin', File('${support.path}/svm_ovr.bin'));
    final receive = ReceivePort();
    await Isolate.spawn(reciterWorker, receive.sendPort);
    _worker = await receive.first as SendPort;
    final ready = await _call('init', [svm.path, encoder.path]);
    names = (ready['names'] as List).cast<String>();
    unknownLabel = ready['unknown'] as String;
    threshold = (ready['threshold'] as num).toDouble();
  }

  Future<Prediction> identify(Float32List samples) async {
    final reply = await _call('predict', [TransferableTypedData.fromList([samples])]);
    return predictionFromMap(reply['prediction'] as Map);
  }

  Future<Map<dynamic, dynamic>> _call(String command, List<Object?> args) async {
    final worker = _worker;
    if (worker == null) {
      throw StateError('الموديل لسه ما تجهّزش.');
    }
    final receive = ReceivePort();
    worker.send([receive.sendPort, command, ...args]);
    final reply = await receive.first as Map;
    if (reply['ok'] != true) {
      throw StateError('${reply['error']}');
    }
    return reply;
  }

  Future<File> _materialize(String asset, File destination) async {
    final data = await rootBundle.load(asset);
    final bytes = data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
    if (destination.existsSync() && destination.lengthSync() == bytes.length) {
      return destination;
    }
    await destination.writeAsBytes(bytes, flush: true);
    return destination;
  }
}
