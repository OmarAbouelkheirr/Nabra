import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

class SvmScore {
  const SvmScore(this.name, this.value);
  final String name;
  final double value;
}

class SvmModel {
  SvmModel._({
    required this.dim,
    required this.gamma,
    required this.threshold,
    required this.unknownLabel,
    required this.names,
    required List<Float32List> duals,
    required List<Float32List> vectors,
    required List<Float64List> svNorms,
    required List<double> intercepts,
  }) : _duals = duals,
       _vectors = vectors,
       _svNorms = svNorms,
       _intercepts = intercepts;

  final int dim;
  final double gamma;
  final double threshold;
  final String unknownLabel;
  final List<String> names;
  final List<Float32List> _duals;
  final List<Float32List> _vectors;
  final List<Float64List> _svNorms;
  final List<double> _intercepts;

  static SvmModel parse(Uint8List bytes) {
    final data = ByteData.sublistView(bytes);
    var offset = 0;
    if (bytes.length < 4 || String.fromCharCodes(bytes.sublist(0, 4)) != 'QSVM') {
      throw FormatException('ملف الـ SVM غير صالح.');
    }
    offset = 4;
    final version = data.getUint32(offset, Endian.little);
    offset += 4;
    if (version != 1) {
      throw FormatException('إصدار ملف الـ SVM غير مدعوم.');
    }
    final classCount = data.getUint32(offset, Endian.little);
    offset += 4;
    final dim = data.getUint32(offset, Endian.little);
    offset += 4;
    final gamma = data.getFloat32(offset, Endian.little);
    offset += 4;
    final threshold = data.getFloat64(offset, Endian.little);
    offset += 8;
    final unknown = _readUtf8(bytes, data, offset);
    offset = unknown.$2;

    final names = <String>[];
    final duals = <Float32List>[];
    final vectors = <Float32List>[];
    final norms = <Float64List>[];
    final intercepts = <double>[];

    for (var i = 0; i < classCount; i++) {
      final name = _readUtf8(bytes, data, offset);
      offset = name.$2;
      final supportCount = data.getUint32(offset, Endian.little);
      offset += 4;
      final intercept = data.getFloat64(offset, Endian.little);
      offset += 8;
      final dual = _readF32(bytes, offset, supportCount);
      offset += supportCount * 4;
      final vector = _readF32(bytes, offset, supportCount * dim);
      offset += supportCount * dim * 4;
      norms.add(_squaredNorms(vector, supportCount, dim));
      names.add(name.$1);
      duals.add(dual);
      vectors.add(vector);
      intercepts.add(intercept);
    }
    if (offset != bytes.length) {
      throw FormatException('ملف الـ SVM طوله غير متوقع.');
    }
    return SvmModel._(
      dim: dim,
      gamma: gamma,
      threshold: threshold,
      unknownLabel: unknown.$1,
      names: names,
      duals: duals,
      vectors: vectors,
      svNorms: norms,
      intercepts: intercepts,
    );
  }

  Float64List scoreAll(Float32List embedding) {
    if (embedding.length != dim) {
      throw StateError('أبعاد البصمة ${embedding.length} لا تطابق الموديل $dim.');
    }
    var selfNorm = 0.0;
    for (final value in embedding) {
      selfNorm += value * value;
    }
    final scores = Float64List(names.length);
    for (var classIndex = 0; classIndex < names.length; classIndex++) {
      final dual = _duals[classIndex];
      final vectors = _vectors[classIndex];
      final norms = _svNorms[classIndex];
      var total = _intercepts[classIndex];
      for (var support = 0; support < dual.length; support++) {
        final base = support * dim;
        var dot = 0.0;
        var k = 0;
        for (; k + 3 < dim; k += 4) {
          dot += embedding[k] * vectors[base + k];
          dot += embedding[k + 1] * vectors[base + k + 1];
          dot += embedding[k + 2] * vectors[base + k + 2];
          dot += embedding[k + 3] * vectors[base + k + 3];
        }
        for (; k < dim; k++) {
          dot += embedding[k] * vectors[base + k];
        }
        final distance = norms[support] + selfNorm - 2.0 * dot;
        total += dual[support] * math.exp(-gamma * distance);
      }
      scores[classIndex] = total;
    }
    return scores;
  }

  List<SvmScore> rankScores(Float64List rawScores) {
    final scores = <SvmScore>[
      for (var i = 0; i < names.length; i++) SvmScore(names[i], rawScores[i]),
    ];
    scores.sort((a, b) => b.value.compareTo(a.value));
    return scores;
  }

  List<SvmScore> rank(Float32List embedding) => rankScores(scoreAll(embedding));
}

(String, int) _readUtf8(Uint8List bytes, ByteData data, int offset) {
  final length = data.getUint16(offset, Endian.little);
  final start = offset + 2;
  return (utf8.decode(bytes.sublist(start, start + length)), start + length);
}

Float32List _readF32(Uint8List bytes, int offset, int count) {
  final copy = Uint8List.fromList(bytes.sublist(offset, offset + count * 4));
  return copy.buffer.asFloat32List();
}

Float64List _squaredNorms(Float32List vectors, int rows, int dim) {
  final norms = Float64List(rows);
  for (var row = 0; row < rows; row++) {
    var energy = 0.0;
    final base = row * dim;
    for (var i = 0; i < dim; i++) {
      final value = vectors[base + i];
      energy += value * value;
    }
    norms[row] = energy;
  }
  return norms;
}
