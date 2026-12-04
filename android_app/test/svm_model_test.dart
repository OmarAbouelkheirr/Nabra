import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:min_qari/engine/svm_model.dart';

void main() {
  test('parses exported QSVM v2 asset and ranks embeddings cleanly', () {
    final file = File('assets/models/svm_ovr.bin');
    expect(file.existsSync(), isTrue);

    final bytes = file.readAsBytesSync();
    final model = SvmModel.parse(bytes);
    expect(model.dim, 512);
    expect(model.names.length, 29);

    final probe = Float32List(model.dim);
    var norm = 0.0;
    for (var i = 0; i < probe.length; i++) {
      final v = math.sin(i * 0.37);
      probe[i] = v;
      norm += v * v;
    }
    final inv = 1.0 / math.sqrt(norm);
    for (var i = 0; i < probe.length; i++) {
      probe[i] *= inv;
    }

    final ranked = model.rank(probe);
    expect(ranked.length, model.names.length);
    for (var i = 1; i < ranked.length; i++) {
      expect(ranked[i - 1].value >= ranked[i].value, isTrue);
    }
    expect(ranked.first.value.isFinite, isTrue);
  });
}
