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
    required Float32List? poolVectors,
    required Float64List? poolNorms,
    required List<Uint32List>? svIndices,
    required List<Float32List> duals,
    required List<Float32List>? legacyVectors,
    required List<Float64List>? legacyNorms,
    required List<double> intercepts,
  }) : _poolVectors = poolVectors,
       _poolNorms = poolNorms,
       _svIndices = svIndices,
       _duals = duals,
       _legacyVectors = legacyVectors,
       _legacyNorms = legacyNorms,
       _intercepts = intercepts;

  final int dim;
  final double gamma;
  final double threshold;
  final String unknownLabel;
  final List<String> names;
  final Float32List? _poolVectors;
  final Float64List? _poolNorms;
  final List<Uint32List>? _svIndices;
  final List<Float32List> _duals;
  final List<Float32List>? _legacyVectors;
  final List<Float64List>? _legacyNorms;
  final List<double> _intercepts;

  static SvmModel parse(Uint8List bytes) {
    final data = ByteData.sublistView(bytes);
    if (bytes.length < 8 || String.fromCharCodes(bytes.sublist(0, 4)) != 'QSVM') {
      throw FormatException('ملف الـ SVM غير صالح.');
    }
    final version = data.getUint32(4, Endian.little);
    if (version == 3) {
      return _parseV3(bytes, data);
    }
    if (version == 1) {
      return _parseV1(bytes, data);
    }
    throw FormatException('إصدار ملف الـ SVM غير مدعوم: $version.');
  }

  static SvmModel _parseV3(Uint8List bytes, ByteData data) {
    var offset = 8;
    final classCount = data.getUint32(offset, Endian.little);
    offset += 4;
    final dim = data.getUint32(offset, Endian.little);
    offset += 4;
    final uniqueSvCount = data.getUint32(offset, Endian.little);
    offset += 4;
    final gamma = data.getFloat32(offset, Endian.little);
    offset += 4;
    final threshold = data.getFloat64(offset, Endian.little);
    offset += 8;
    final unknown = _readUtf8(bytes, data, offset);
    offset = unknown.$2;

    final poolFloats = uniqueSvCount * dim;
    final poolVectors = _readF16AsF32(data, offset, poolFloats);
    offset += poolFloats * 2;
    final poolNorms = _squaredNorms(poolVectors, uniqueSvCount, dim);

    final names = <String>[];
    final svIndices = <Uint32List>[];
    final duals = <Float32List>[];
    final intercepts = <double>[];

    for (var i = 0; i < classCount; i++) {
      final name = _readUtf8(bytes, data, offset);
      offset = name.$2;
      final supportCount = data.getUint32(offset, Endian.little);
      offset += 4;
      final intercept = data.getFloat64(offset, Endian.little);
      offset += 8;
      final indices = _readU32(bytes, offset, supportCount);
      offset += supportCount * 4;
      final dual = _readF32(bytes, offset, supportCount);
      offset += supportCount * 4;

      names.add(name.$1);
      svIndices.add(indices);
      duals.add(dual);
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
      poolVectors: poolVectors,
      poolNorms: poolNorms,
      svIndices: svIndices,
      duals: duals,
      legacyVectors: null,
      legacyNorms: null,
      intercepts: intercepts,
    );
  }

  static SvmModel _parseV1(Uint8List bytes, ByteData data) {
    var offset = 8;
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
      poolVectors: null,
      poolNorms: null,
      svIndices: null,
      duals: duals,
      legacyVectors: vectors,
      legacyNorms: norms,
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

    final pool = _poolVectors;
    final poolNorms = _poolNorms;
    final svIndices = _svIndices;
    if (pool != null && poolNorms != null && svIndices != null) {
      // QSVM v2 fast path: evaluate RBF kernel ONCE per unique support vector.
      final uniqueCount = poolNorms.length;
      final kernels = Float64List(uniqueCount);
      for (var u = 0; u < uniqueCount; u++) {
        final base = u * dim;
        var dot = 0.0;
        var k = 0;
        for (; k + 3 < dim; k += 4) {
          dot += embedding[k] * pool[base + k];
          dot += embedding[k + 1] * pool[base + k + 1];
          dot += embedding[k + 2] * pool[base + k + 2];
          dot += embedding[k + 3] * pool[base + k + 3];
        }
        for (; k < dim; k++) {
          dot += embedding[k] * pool[base + k];
        }
        final distance = poolNorms[u] + selfNorm - 2.0 * dot;
        kernels[u] = math.exp(-gamma * distance);
      }

      final scores = Float64List(names.length);
      for (var classIndex = 0; classIndex < names.length; classIndex++) {
        final dual = _duals[classIndex];
        final indices = svIndices[classIndex];
        var total = _intercepts[classIndex];
        for (var s = 0; s < dual.length; s++) {
          total += dual[s] * kernels[indices[s]];
        }
        scores[classIndex] = total;
      }
      return scores;
    }

    // Legacy QSVM v1 path
    final legacyVectors = _legacyVectors!;
    final legacyNorms = _legacyNorms!;
    final scores = Float64List(names.length);
    for (var classIndex = 0; classIndex < names.length; classIndex++) {
      final dual = _duals[classIndex];
      final vectors = legacyVectors[classIndex];
      final norms = legacyNorms[classIndex];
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

Uint32List _readU32(Uint8List bytes, int offset, int count) {
  final copy = Uint8List.fromList(bytes.sublist(offset, offset + count * 4));
  return copy.buffer.asUint32List();
}

final Float32List _f16Table = _buildFloat16Table();

Float32List _buildFloat16Table() {
  final table = Float32List(65536);
  final scratch = ByteData(4);
  for (var bits = 0; bits < 65536; bits++) {
    final sign = (bits & 0x8000) << 16;
    final exp = (bits >> 10) & 0x1F;
    final mant = bits & 0x03FF;
    int f32Bits;
    if (exp == 0) {
      if (mant == 0) {
        f32Bits = sign;
      } else {
        var m = mant;
        var e = -14;
        while ((m & 0x0400) == 0) {
          m <<= 1;
          e--;
        }
        m &= 0x03FF;
        f32Bits = sign | ((e + 127) << 23) | (m << 13);
      }
    } else if (exp == 31) {
      f32Bits = sign | 0x7F800000 | (mant << 13);
    } else {
      f32Bits = sign | ((exp + 112) << 23) | (mant << 13);
    }
    scratch.setUint32(0, f32Bits, Endian.little);
    table[bits] = scratch.getFloat32(0, Endian.little);
  }
  return table;
}

Float32List _readF16AsF32(ByteData data, int offset, int count) {
  final out = Float32List(count);
  final lut = _f16Table;
  var pos = offset;
  for (var i = 0; i < count; i++) {
    out[i] = lut[data.getUint16(pos, Endian.little)];
    pos += 2;
  }
  return out;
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
