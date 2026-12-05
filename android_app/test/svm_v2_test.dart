import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:min_qari/engine/svm_model.dart';

int _f32ToF16(double value) {
  // Simple encoder for normal test values (matches IEEE-754 half precision).
  final bd = ByteData(4)..setFloat32(0, value, Endian.little);
  final bits = bd.getUint32(0, Endian.little);
  final sign = (bits >> 16) & 0x8000;
  final exp = ((bits >> 23) & 0xFF) - 127 + 15;
  final mant = (bits >> 13) & 0x03FF;
  if (exp <= 0) {
    return sign;
  }
  if (exp >= 31) {
    return sign | 0x7C00;
  }
  return sign | (exp << 10) | mant;
}

void main() {
  test('QSVM v2 parses deduplicated float16 SV pool and matches exact RBF math', () {
    const dim = 4;
    const gamma = 1.5;
    const threshold = -0.1;
    final pool = <List<double>>[
      [1.0, 0.0, 0.0, 0.0],
      [0.0, 1.0, 0.0, 0.0],
      [0.5, 0.5, 0.5, 0.5],
    ];
    final classes = ['شيخ أ', 'شيخ ب'];
    final classIndices = [
      [0, 2],
      [1, 2],
    ];
    final classDuals = [
      [1.2, -0.4],
      [0.9, 0.5],
    ];
    final intercepts = [-0.2, 0.1];

    final out = BytesBuilder();
    void addU16(int v) => out.add((ByteData(2)..setUint16(0, v, Endian.little)).buffer.asUint8List());
    void addU32(int v) => out.add((ByteData(4)..setUint32(0, v, Endian.little)).buffer.asUint8List());
    void addF32(double v) => out.add((ByteData(4)..setFloat32(0, v, Endian.little)).buffer.asUint8List());
    void addF64(double v) => out.add((ByteData(8)..setFloat64(0, v, Endian.little)).buffer.asUint8List());
    void addStr(String s) {
      final b = utf8.encode(s);
      addU16(b.length);
      out.add(b);
    }

    out.add(ascii.encode('QSVM'));
    addU32(3); // v3 (deduplicated float16 SV pool)
    addU32(classes.length);
    addU32(dim);
    addU32(pool.length);
    addF32(gamma);
    addF64(threshold);
    addStr('القارئ غير معروف');

    for (final vec in pool) {
      for (final v in vec) {
        addU16(_f32ToF16(v));
      }
    }

    for (var c = 0; c < classes.length; c++) {
      addStr(classes[c]);
      addU32(classIndices[c].length);
      addF64(intercepts[c]);
      for (final idx in classIndices[c]) {
        addU32(idx);
      }
      for (final d in classDuals[c]) {
        addF32(d);
      }
    }

    final model = SvmModel.parse(out.toBytes());
    expect(model.dim, dim);
    expect(model.names, classes);

    final x = Float32List.fromList([0.8, 0.6, 0.0, 0.0]);
    final got = model.scoreAll(x);

    // Reference math
    double kVal(List<double> sv) {
      var dist = 0.0;
      for (var i = 0; i < dim; i++) {
        final d = x[i] - sv[i];
        dist += d * d;
      }
      return math.exp(-gamma * dist);
    }

    final exp0 = intercepts[0] + classDuals[0][0] * kVal(pool[0]) + classDuals[0][1] * kVal(pool[2]);
    final exp1 = intercepts[1] + classDuals[1][0] * kVal(pool[1]) + classDuals[1][1] * kVal(pool[2]);

    expect(got[0], closeTo(exp0, 1e-3));
    expect(got[1], closeTo(exp1, 1e-3));
  });
}
