import 'dart:math' as math;

import 'quran_dataset.dart';
import 'quran_normalizer.dart';
import 'quran_prediction.dart';

final List<String> _istiadhaTokens = normalizeQuranTokens('أعوذ بالله من الشيطان الرجيم');
final List<String> _basmalaTokens = normalizeQuranTokens('بسم الله الرحمن الرحيم');

int levenshteinDistance(String a, String b) {
  if (a == b) return 0;
  var la = a.length;
  var lb = b.length;
  if (la == 0) return lb;
  if (lb == 0) return la;
  if (la < lb) {
    final tmpS = a;
    a = b;
    b = tmpS;
    final tmpL = la;
    la = lb;
    lb = tmpL;
  }
  var prev = List<int>.generate(lb + 1, (i) => i);
  var cur = List<int>.filled(lb + 1, 0);
  for (var i = 1; i <= la; i++) {
    cur[0] = i;
    final ca = a.codeUnitAt(i - 1);
    for (var j = 1; j <= lb; j++) {
      final cost = ca == b.codeUnitAt(j - 1) ? 0 : 1;
      final del = prev[j] + 1;
      final ins = cur[j - 1] + 1;
      final sub = prev[j - 1] + cost;
      var m = del < ins ? del : ins;
      if (sub < m) m = sub;
      cur[j] = m;
    }
    final swap = prev;
    prev = cur;
    cur = swap;
  }
  return prev[lb];
}

double charSimilarity(String a, String b) {
  if (a == b) return 1.0;
  final mx = math.max(a.length, b.length);
  if (mx == 0) return 0.0;
  return 1.0 - (levenshteinDistance(a, b) / mx);
}

double wordSimilarity(String qw, String qSkel, String cw, String cSkel) {
  if (qw == cw) return 1.0;
  final s = charSimilarity(qw, cw);
  if (s >= 0.72) return s;
  if (qSkel.isNotEmpty && cSkel.isNotEmpty) {
    if (qSkel == cSkel) return 0.90;
    final ss = charSimilarity(qSkel, cSkel);
    if (ss >= 0.80) return math.max(s, ss * 0.88);
  }
  return s;
}

/// Collapses consecutive repeated phrases (1..6 words) common in Mujawwad recitation.
List<String> collapseConsecutiveRepetitions(List<String> tokens) {
  if (tokens.length < 2) return List<String>.of(tokens);
  var out = List<String>.of(tokens);
  var changed = true;
  while (changed) {
    changed = false;
    for (var n = 6; n >= 1; n--) {
      var i = 0;
      final next = <String>[];
      while (i < out.length) {
        if (i + 2 * n <= out.length) {
          var matches = 0;
          for (var k = 0; k < n; k++) {
            if (charSimilarity(out[i + k], out[i + n + k]) >= 0.82) {
              matches++;
            }
          }
          if (matches == n) {
            for (var k = 0; k < n; k++) {
              next.add(out[i + k]);
            }
            i += 2 * n;
            changed = true;
            continue;
          }
        }
        next.add(out[i]);
        i++;
      }
      out = next;
    }
  }
  return out;
}

(List<String>, bool) stripLeadingPhrase(
  List<String> tokens,
  List<String> phrase, {
  double minSim = 0.72,
}) {
  final n = phrase.length;
  if (tokens.length < n) return (tokens, false);
  final head = tokens.sublist(0, n).join(' ');
  final target = phrase.join(' ');
  if (charSimilarity(head, target) >= minSim) {
    return (tokens.sublist(n), true);
  }
  return (tokens, false);
}

class _AlignmentResult {
  const _AlignmentResult({
    required this.cFirst,
    required this.cLast,
    required this.matchedWords,
    required this.matchedChars,
    required this.charSim,
    required this.composite,
  });

  final int cFirst;
  final int cLast;
  final int matchedWords;
  final int matchedChars;
  final double charSim;
  final double composite;
}

class QuranMatcher {
  QuranMatcher(this.dataset) {
    final total = dataset.totalTokens;
    for (var i = 0; i < total; i++) {
      final tok = dataset.tokens[i];
      (_wordPostings[tok.norm] ??= <int>[]).add(i);
      if (i + 1 < total) {
        final bg = '${tok.norm} ${dataset.tokens[i + 1].norm}';
        (_bigramPostings[bg] ??= <int>[]).add(i);
      }
      if (tok.norm.length >= 3) {
        final seen = <String>{};
        for (var c = 0; c <= tok.norm.length - 3; c++) {
          final tri = tok.norm.substring(c, c + 3);
          if (seen.add(tri)) {
            (_trigramPostings[tri] ??= <int>[]).add(i);
          }
        }
      }
    }
    _wordPostings.forEach((w, pos) {
      _wordIdf[w] = math.log((total + 1.0) / (pos.length + 1.0));
    });
  }

  final QuranDataset dataset;
  final Map<String, List<int>> _wordPostings = {};
  final Map<String, List<int>> _bigramPostings = {};
  final Map<String, List<int>> _trigramPostings = {};
  final Map<String, double> _wordIdf = {};

  QuranPrediction match(
    String transcript, {
    double? audioDurationSec,
    int inferenceDurationMs = 0,
    String modelVersion = '',
    double minScore = 0.62,
    double minCharSim = 0.65,
    int minMatchedWords = 2,
    int minMatchedChars = 8,
    double ambiguityMargin = 0.045,
  }) {
    final watch = Stopwatch()..start();
    final normFull = normalizeQuranStrict(transcript);
    final rawTokens = normFull.isEmpty ? const <String>[] : normFull.split(' ');

    if (rawTokens.isEmpty) {
      final status = (audioDurationSec != null && audioDurationSec < 2.0)
          ? QuranRecognitionStatus.insufficientAudio
          : QuranRecognitionStatus.notRecognized;
      return QuranPrediction(
        status: status,
        inferenceDurationMs: inferenceDurationMs,
        matchingDurationMs: watch.elapsedMilliseconds,
        modelVersion: modelVersion,
        failureReason: 'empty_transcript',
      );
    }

    var (tokens, _) = stripLeadingPhrase(rawTokens, _istiadhaTokens);
    tokens = collapseConsecutiveRepetitions(tokens);

    final totalChars = tokens.fold<int>(0, (acc, w) => acc + w.length);
    if (tokens.length < 2 && totalChars < minMatchedChars) {
      final status = (audioDurationSec != null && audioDurationSec < 2.5)
          ? QuranRecognitionStatus.insufficientAudio
          : QuranRecognitionStatus.notRecognized;
      return QuranPrediction(
        status: status,
        inferenceDurationMs: inferenceDurationMs,
        matchingDurationMs: watch.elapsedMilliseconds,
        modelVersion: modelVersion,
        failureReason: 'too_short',
      );
    }

    final (withoutBasmala, hadBasmala) = stripLeadingPhrase(tokens, _basmalaTokens);
    if (hadBasmala && withoutBasmala.length >= 3) {
      final stripped = _searchTokens(
        withoutBasmala,
        inferenceDurationMs: inferenceDurationMs,
        matchingDurationMs: watch.elapsedMilliseconds,
        modelVersion: modelVersion,
        minScore: minScore,
        minCharSim: minCharSim,
        minMatchedWords: minMatchedWords,
        minMatchedChars: minMatchedChars,
        ambiguityMargin: ambiguityMargin,
      );
      if (stripped.hasPassage) {
        final first = stripped.passages.first;
        if (!(first.surahNumber == 1 && first.startAyah == 2)) {
          return QuranPrediction(
            status: stripped.status,
            passages: stripped.passages,
            alternatives: stripped.alternatives,
            matchingScore: stripped.matchingScore,
            inferenceDurationMs: inferenceDurationMs,
            matchingDurationMs: watch.elapsedMilliseconds,
            modelVersion: modelVersion,
          );
        }
      }
    }

    final res = _searchTokens(
      tokens,
      inferenceDurationMs: inferenceDurationMs,
      matchingDurationMs: watch.elapsedMilliseconds,
      modelVersion: modelVersion,
      minScore: minScore,
      minCharSim: minCharSim,
      minMatchedWords: minMatchedWords,
      minMatchedChars: minMatchedChars,
      ambiguityMargin: ambiguityMargin,
    );
    return QuranPrediction(
      status: res.status,
      passages: res.passages,
      alternatives: res.alternatives,
      matchingScore: res.matchingScore,
      inferenceDurationMs: inferenceDurationMs,
      matchingDurationMs: watch.elapsedMilliseconds,
      modelVersion: modelVersion,
      failureReason: res.failureReason,
    );
  }

  List<(int, int)> _retrieveCandidates(List<String> qTokens, {int topK = 16}) {
    final m = qTokens.length;
    const binSize = 8;
    final votes = <int, double>{};

    // 1. Word bigrams
    for (var i = 0; i < m - 1; i++) {
      final bg = '${qTokens[i]} ${qTokens[i + 1]}';
      final postings = _bigramPostings[bg];
      if (postings != null && postings.length <= 300) {
        final w = 3.0 * ((_wordIdf[qTokens[i]] ?? 2.0) + (_wordIdf[qTokens[i + 1]] ?? 2.0));
        for (final pos in postings) {
          final anchor = (pos - i) ~/ binSize;
          votes[anchor] = (votes[anchor] ?? 0.0) + w;
        }
      }
    }

    // 2. Word unigrams
    final maxDf = votes.isNotEmpty ? 450 : 2000;
    for (var i = 0; i < m; i++) {
      final qw = qTokens[i];
      final postings = _wordPostings[qw];
      if (postings != null && postings.length <= maxDf) {
        final w = _wordIdf[qw] ?? 1.0;
        for (final pos in postings) {
          final anchor = (pos - i) ~/ binSize;
          votes[anchor] = (votes[anchor] ?? 0.0) + w;
        }
      }
    }

    // 3. Char trigram fallback
    if (votes.length < 5) {
      final total = dataset.totalTokens;
      for (var i = 0; i < m; i++) {
        final qw = qTokens[i];
        if (qw.length < 3) continue;
        for (var c = 0; c <= qw.length - 3; c++) {
          final tri = qw.substring(c, c + 3);
          final postings = _trigramPostings[tri];
          if (postings != null && postings.length <= 400) {
            final w = 0.35 * math.log((total + 1.0) / (postings.length + 1.0));
            for (final pos in postings) {
              final anchor = (pos - i) ~/ binSize;
              votes[anchor] = (votes[anchor] ?? 0.0) + w;
            }
          }
        }
      }
    }

    if (votes.isEmpty) return const [];

    final ranked = votes.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
    final pad = math.min(18, math.max(10, m ~/ 2 + 6));
    final minSep = math.max(6, m ~/ 2);
    final windows = <(int, int)>[];
    final centers = <int>[];

    for (final entry in ranked) {
      final center = entry.key * binSize;
      var tooClose = false;
      for (final prev in centers) {
        if ((center - prev).abs() < minSep) {
          tooClose = true;
          break;
        }
      }
      if (tooClose) continue;
      centers.add(center);
      final ws = math.max(0, center - pad);
      final we = math.min(dataset.totalTokens, center + m + pad);
      windows.add((ws, we));
      if (windows.length >= topK) break;
    }
    return windows;
  }

  _AlignmentResult? _alignWindow(
    List<String> qTokens,
    List<String> qSkels,
    int winStart,
    int winEnd,
  ) {
    final m = qTokens.length;
    final n = winEnd - winStart;
    if (m == 0 || n <= 0) return null;

    final cols = n + 1;
    final dp = List<double>.filled((m + 1) * cols, 0.0);
    final bt = List<int>.filled((m + 1) * cols, 0);

    var bestScore = 0.0;
    var bestI = 0;
    var bestJ = 0;
    const gapPenalty = -1.05;

    for (var i = 1; i <= m; i++) {
      final qw = qTokens[i - 1];
      final qs = qSkels[i - 1];
      final rowOff = i * cols;
      final prevOff = (i - 1) * cols;
      for (var j = 1; j <= n; j++) {
        final ctok = dataset.tokens[winStart + j - 1];
        final sim = wordSimilarity(qw, qs, ctok.norm, ctok.skel);
        final sub = sim >= 0.62 ? (2.0 * sim) : (-1.25 * (1.0 - sim));
        final dVal = dp[prevOff + j - 1] + sub;
        final uVal = dp[prevOff + j] + gapPenalty;
        final lVal = dp[rowOff + j - 1] + gapPenalty;

        var val = 0.0;
        var dir = 0;
        if (dVal > val) {
          val = dVal;
          dir = 1;
        }
        if (uVal > val) {
          val = uVal;
          dir = 2;
        }
        if (lVal > val) {
          val = lVal;
          dir = 3;
        }
        dp[rowOff + j] = val;
        bt[rowOff + j] = dir;
        if (val > bestScore) {
          bestScore = val;
          bestI = i;
          bestJ = j;
        }
      }
    }

    if (bestScore <= 0.0) return null;

    var i = bestI;
    var j = bestJ;
    var matchedWords = 0;
    var matchedChars = 0;
    var cFirst = 1 << 30;
    var cLast = -1;
    var qFirst = 1 << 30;
    var qLast = -1;

    while (i > 0 && j > 0 && bt[i * cols + j] != 0) {
      final dir = bt[i * cols + j];
      if (dir == 1) {
        final qw = qTokens[i - 1];
        final cIdx = winStart + j - 1;
        final ctok = dataset.tokens[cIdx];
        if (wordSimilarity(qw, qSkels[i - 1], ctok.norm, ctok.skel) >= 0.62) {
          matchedWords++;
          matchedChars += qw.length;
        }
        if (i - 1 < qFirst) qFirst = i - 1;
        if (i - 1 > qLast) qLast = i - 1;
        if (cIdx < cFirst) cFirst = cIdx;
        if (cIdx > cLast) cLast = cIdx;
        i--;
        j--;
      } else if (dir == 2) {
        if (i - 1 < qFirst) qFirst = i - 1;
        if (i - 1 > qLast) qLast = i - 1;
        i--;
      } else {
        final cIdx = winStart + j - 1;
        if (cIdx < cFirst) cFirst = cIdx;
        if (cIdx > cLast) cLast = cIdx;
        j--;
      }
    }

    if (cLast < cFirst || qLast < qFirst) return null;

    final qSub = qTokens.sublist(qFirst, qLast + 1).join(' ');
    final cBuf = StringBuffer();
    for (var idx = cFirst; idx <= cLast; idx++) {
      if (idx > cFirst) cBuf.write(' ');
      cBuf.write(dataset.tokens[idx].norm);
    }
    final cSim = charSimilarity(qSub, cBuf.toString());
    final qCov = matchedWords / m;
    final swNorm = math.min(1.0, bestScore / (2.0 * m));
    final spanLen = math.max(1, qLast - qFirst + 1);
    final localDensity = matchedWords / spanLen;
    final composite = 0.42 * cSim + 0.33 * swNorm + 0.15 * qCov + 0.10 * localDensity;

    return _AlignmentResult(
      cFirst: cFirst,
      cLast: cLast,
      matchedWords: matchedWords,
      matchedChars: matchedChars,
      charSim: cSim,
      composite: composite,
    );
  }

  List<QuranPassage> _buildPassages(int cFirst, int cLast, double score) {
    final bySurah = <int, List<int>>{};
    for (var idx = cFirst; idx <= cLast; idx++) {
      final s = dataset.tokens[idx].surah;
      (bySurah[s] ??= <int>[]).add(idx);
    }
    final surahIds = bySurah.keys.toList()..sort();
    final passages = <QuranPassage>[];

    for (final sNum in surahIds) {
      final idxs = bySurah[sNum]!;
      if (surahIds.length > 1 && idxs.length < 2) continue;
      final sFirst = idxs.first;
      final sLast = idxs.last;
      final startAyah = dataset.tokens[sFirst].ayah;
      final endAyah = dataset.tokens[sLast].ayah;
      final firstOfStart = dataset.ayahFirstToken[QuranDataset.ayahKey(sNum, startAyah)] ?? sFirst;
      final lastOfEnd = dataset.ayahLastToken[QuranDataset.ayahKey(sNum, endAyah)] ?? sLast;

      passages.add(
        QuranPassage(
          surahNumber: sNum,
          surahName: dataset.surahNames[sNum] ?? '$sNum',
          startAyah: startAyah,
          endAyah: endAyah,
          startsMidAyah: sFirst > firstOfStart,
          endsMidAyah: sLast < lastOfEnd,
          canonicalAyahs: dataset.resolveAyahs(sNum, startAyah, endAyah),
          score: score,
        ),
      );
    }
    return passages;
  }

  QuranPrediction _searchTokens(
    List<String> qTokens, {
    required int inferenceDurationMs,
    required int matchingDurationMs,
    required String modelVersion,
    required double minScore,
    required double minCharSim,
    required int minMatchedWords,
    required int minMatchedChars,
    required double ambiguityMargin,
  }) {
    final qSkels = [for (final w in qTokens) skeletonQuranWord(w)];
    final windows = _retrieveCandidates(qTokens);
    if (windows.isEmpty) {
      return QuranPrediction(
        status: QuranRecognitionStatus.notRecognized,
        inferenceDurationMs: inferenceDurationMs,
        matchingDurationMs: matchingDurationMs,
        modelVersion: modelVersion,
        failureReason: 'no_candidates',
      );
    }

    final scored = <_AlignmentResult>[];
    for (final (ws, we) in windows) {
      final res = _alignWindow(qTokens, qSkels, ws, we);
      if (res != null) scored.add(res);
    }
    if (scored.isEmpty) {
      return QuranPrediction(
        status: QuranRecognitionStatus.notRecognized,
        inferenceDurationMs: inferenceDurationMs,
        matchingDurationMs: matchingDurationMs,
        modelVersion: modelVersion,
        failureReason: 'no_alignment',
      );
    }

    scored.sort((a, b) => b.composite.compareTo(a.composite));
    final unique = <_AlignmentResult>[];
    for (final cand in scored) {
      final overlaps = unique.any(
        (u) => !(cand.cLast < u.cFirst || cand.cFirst > u.cLast),
      );
      if (!overlaps) unique.add(cand);
    }

    final best = unique.first;
    final second = unique.length > 1 ? unique[1] : null;
    final secondScore = second?.composite ?? 0.0;

    if (best.matchedWords < minMatchedWords ||
        best.matchedChars < minMatchedChars ||
        best.charSim < minCharSim ||
        best.composite < minScore) {
      return QuranPrediction(
        status: QuranRecognitionStatus.notRecognized,
        matchingScore: best.composite,
        inferenceDurationMs: inferenceDurationMs,
        matchingDurationMs: matchingDurationMs,
        modelVersion: modelVersion,
        failureReason: 'below_threshold',
      );
    }

    final passages = _buildPassages(best.cFirst, best.cLast, best.composite);
    if (passages.isEmpty) {
      return QuranPrediction(
        status: QuranRecognitionStatus.notRecognized,
        inferenceDurationMs: inferenceDurationMs,
        matchingDurationMs: matchingDurationMs,
        modelVersion: modelVersion,
        failureReason: 'empty_passage',
      );
    }

    if (second != null &&
        (best.composite - secondScore) < ambiguityMargin &&
        secondScore >= minScore) {
      final alts = <QuranPassage>[];
      for (final altCand in unique.take(3)) {
        if ((best.composite - altCand.composite) < ambiguityMargin + 0.02) {
          final p = _buildPassages(altCand.cFirst, altCand.cLast, altCand.composite);
          if (p.isNotEmpty) alts.add(p.first);
        }
      }
      return QuranPrediction(
        status: QuranRecognitionStatus.ambiguous,
        passages: passages,
        alternatives: alts,
        matchingScore: best.composite,
        inferenceDurationMs: inferenceDurationMs,
        matchingDurationMs: matchingDurationMs,
        modelVersion: modelVersion,
      );
    }

    final isPartial = passages.any((p) => p.isPartial);
    return QuranPrediction(
      status: isPartial
          ? QuranRecognitionStatus.partial
          : QuranRecognitionStatus.recognized,
      passages: passages,
      matchingScore: best.composite,
      inferenceDurationMs: inferenceDurationMs,
      matchingDurationMs: matchingDurationMs,
      modelVersion: modelVersion,
    );
  }
}
