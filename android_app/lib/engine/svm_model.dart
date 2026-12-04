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
    required this._uniqueVectors,
    required this._uniqueNorms,
    required this._indices,
    required this._duals,
    required this._intercepts,
  });

  final int dim;
  final double gamma;
  final double threshold;
  final String unknownLabel;
  final List<String> names;
  final Float32List _uniqueVectors;
  final Float64List _uniqueNorms;
  final List<Uint32List> _indices;
  final List<Float32List> _duals;
  final List<double> _intercepts;

  static SvmModel parse(Uint8List bytes) {
    final data = ByteData.sublistView(bytes);
    if (bytes.length < 4 || String.fromCharCodes(bytes.sublist(0, 4)) != 'QSVM') {
      throw const FormatException('ملف الـ SVM غير صالح.');
    }
    var offset = 4;
    final version = data.getUint32(offset, Endian.little);
    offset += 4;
    if (version != 1 && version != 2) {
      throw const FormatException('إصدار ملف الـ SVM غير مدعوم.');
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

    if (version == 2) {
      final uniqueCount = data.getUint32(offset, Endian.little);
      offset += 4;
      final uniqueVectors = _readF16AsF32(data, offset, uniqueCount * dim);
      offset += uniqueCount * dim * 2;
      final uniqueNorms = _squaredNorms(uniqueVectors, uniqueCount, dim);

      final names = <String>[];
      final indicesList = <Uint32List>[];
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
        indicesList.add(indices);
        duals.add(dual);
        intercepts.add(intercept);
      }
      if (offset != bytes.length) {
        throw const FormatException('ملف الـ SVM طوله غير متوقع.');
      }
      return SvmModel._(
        dim: dim,
        gamma: gamma,
        threshold: threshold,
        unknownLabel: unknown.$1,
        names: names,
        uniqueVectors: uniqueVectors,
        uniqueNorms: uniqueNorms,
        indices: indicesList,
        duals: duals,
        intercepts: intercepts,
      );
    }

    // Legacy v1 fallback
    final names = <String>[];
    final duals = <Float32List>[];
    final vectorChunks = <Float32List>[];
    final indicesList = <Uint32List>[];
    final intercepts = <double>[];
    var totalRows = 0;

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
      final indices = Uint32List(supportCount);
      for (var s = 0; s < supportCount; s++) {
        indices[s] = totalRows + s;
      }
      totalRows += supportCount;
      names.add(name.$1);
      duals.add(dual);
      vectorChunks.add(vector);
      indicesList.add(indices);
      intercepts.add(intercept);
    }
    if (offset != bytes.length) {
      throw const FormatException('ملف الـ SVM طوله غير متوقع.');
    }
    final merged = Float32List(totalRows * dim);
    var writePos = 0;
    for (final chunk in vectorChunks) {
      merged.setRange(writePos, writePos + chunk.length, chunk);
      writePos += chunk.length;
    }
    return SvmModel._(
      dim: dim,
      gamma: gamma,
      threshold: threshold,
      unknownLabel: unknown.$1,
      names: names,
      uniqueVectors: merged,
      uniqueNorms: _squaredNorms(merged, totalRows, dim),
      indices: indicesList,
      duals: duals,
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

    final uniqueCount = _uniqueNorms.length;
    final kernels = Float64List(uniqueCount);
    final vectors = _uniqueVectors;
    final norms = _uniqueNorms;
    final negGamma = -gamma;

    for (var u = 0; u < uniqueCount; u++) {
      final base = u * dim;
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
      final distance = norms[u] + selfNorm - 2.0 * dot;
      kernels[u] = math.exp(negGamma * distance);
    }

    final scores = Float64List(names.length);
    for (var classIndex = 0; classIndex < names.length; classIndex++) {
      final dual = _duals[classIndex];
      final indices = _indices[classIndex];
      var total = _intercepts[classIndex];
      for (var s = 0; s < dual.length; s++) {
        total += dual[s] * kernels[indices[s]];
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

Uint32List _readU32(Uint8List bytes, int offset, int count) {
  final copy = Uint8List.fromList(bytes.sublist(offset, offset + count * 4));
  return copy.buffer.asUint32List();
}

Float32List _readF32(Uint8List bytes, int offset, int count) {
  final copy = Uint8List.fromList(bytes.sublist(offset, offset + count * 4));
  return copy.buffer.asFloat32List();
}

Float32List _readF16AsF32(ByteData data, int offset, int count) {
  final out = Float32List(count);
  final scratch = ByteData(4);
  for (var i = 0; i < count; i++) {
    final bits = data.getUint16(offset + i * 2, Endian.little);
    final sign = (bits & 0x8000) << 16;
    final exp = (bits >> 10) & 0x1F;
    final frac = bits & 0x03FF;
    int f32Bits;
    if (exp == 0) {
      if (frac == 0) {
        f32Bits = sign;
      } else {
        var m = frac;
        var e = 127 - 14;
        while ((m & 0x0400) == 0) {
          m <<= 1;
          e--;
        }
        m &= 0x03FF;
        f32Bits = sign | (e << 23) | (m << 13);
      }
    } else if (exp == 31) {
      f32Bits = sign | 0x7F800000 | (frac << 13);
    } else {
      f32Bits = sign | ((exp + (127 - 15)) << 23) | (frac << 13);
    }
    scratch.setUint32(0, f32Bits, Endian.little);
    out[i] = scratch.getFloat32(0, Endian.little);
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
