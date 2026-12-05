/// Deterministic, idempotent Arabic Quran text normalization.
///
/// Mirrors the 29-letter Uthmani alphabet produced by `Abdou/quran-asr-small`
/// while never altering the authoritative Quran display text.
const Set<int> _allowedLetterCodes = {
  0x0621, // ء
  0x0627, // ا
  0x0628, // ب
  0x062A, // ت
  0x062B, // ث
  0x062C, // ج
  0x062D, // ح
  0x062E, // خ
  0x062F, // د
  0x0630, // ذ
  0x0631, // ر
  0x0632, // ز
  0x0633, // س
  0x0634, // ش
  0x0635, // ص
  0x0636, // ض
  0x0637, // ط
  0x0638, // ظ
  0x0639, // ع
  0x063A, // غ
  0x0641, // ف
  0x0642, // ق
  0x0643, // ك
  0x0644, // ل
  0x0645, // م
  0x0646, // ن
  0x0647, // ه
  0x0648, // و
  0x064A, // ي
};

const Map<int, int> _foldMap = {
  0x0623: 0x0627, // أ -> ا
  0x0625: 0x0627, // إ -> ا
  0x0622: 0x0627, // آ -> ا
  0x0671: 0x0627, // ٱ -> ا
  0x0672: 0x0627, // ٲ -> ا
  0x0673: 0x0627, // ٳ -> ا
  0x0649: 0x064A, // ى -> ي
  0x0626: 0x064A, // ئ -> ي
  0x06D2: 0x064A, // ے -> ي
  0x06CC: 0x064A, // ی -> ي
  0x0624: 0x0648, // ؤ -> و
  0x0629: 0x0647, // ة -> ه
  0x06A9: 0x0643, // ک -> ك
  0x06AF: 0x0643, // گ -> ك
  0x067E: 0x0628, // پ -> ب
  0x0686: 0x062C, // چ -> ج
  0x0698: 0x0632, // ژ -> ز
  0x06A4: 0x0641, // ڤ -> ف
};

bool _isIgnorableMark(int code) {
  return (code >= 0x0610 && code <= 0x061A) ||
      (code >= 0x064B && code <= 0x065F) ||
      code == 0x0670 ||
      (code >= 0x06D6 && code <= 0x06ED) ||
      (code >= 0x08D3 && code <= 0x08FF) ||
      code == 0x0640 ||
      code == 0x06DE ||
      code == 0x06E9 ||
      (code >= 0x200B && code <= 0x200F) ||
      code == 0xFEFF ||
      (code >= 0x0660 && code <= 0x0669) ||
      (code >= 0x06F0 && code <= 0x06F9) ||
      (code >= 0x0030 && code <= 0x0039);
}

String normalizeQuranWord(String word) {
  if (word.isEmpty) return '';
  final buf = StringBuffer();
  for (final code in word.runes) {
    if (_isIgnorableMark(code)) continue;
    final mapped = _foldMap[code] ?? code;
    if (_allowedLetterCodes.contains(mapped)) {
      buf.writeCharCode(mapped);
    }
  }
  return buf.toString();
}

String normalizeQuranStrict(String text) {
  if (text.isEmpty) return '';
  final cleaned = text.replaceAll('▁', ' ').replaceAll('\u00A0', ' ');
  final words = <String>[];
  for (final raw in cleaned.split(RegExp(r'\s+'))) {
    if (raw.isEmpty) continue;
    final w = normalizeQuranWord(raw);
    if (w.isEmpty) continue;
    // Rejoin lone alif/ya split off by Uthmani open tanween.
    if ((w == 'ا' || w == 'ي') && words.isNotEmpty) {
      words[words.length - 1] = '${words.last}$w';
    } else {
      words.add(w);
    }
  }
  return words.join(' ');
}

List<String> normalizeQuranTokens(String text) {
  final norm = normalizeQuranStrict(text);
  if (norm.isEmpty) return const [];
  return norm.split(' ');
}

/// Relaxed orthographic skeleton (drops alif and hamza for Uthmani/Imla'i tolerance).
String skeletonQuranWord(String word) {
  if (word.isEmpty) return '';
  return word.replaceAll('ا', '').replaceAll('ء', '');
}

String normalizeQuranRelaxed(String text) {
  final tokens = normalizeQuranTokens(text);
  final out = <String>[];
  for (final w in tokens) {
    final s = skeletonQuranWord(w);
    if (s.isNotEmpty) out.add(s);
  }
  return out.join(' ');
}
