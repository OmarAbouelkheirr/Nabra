String normalizeArabic(String input) {
  return input
      .trim()
      .replaceAll(RegExp(r'[\u064B-\u065F\u0670]'), '')
      .replaceAll('أ', 'ا')
      .replaceAll('إ', 'ا')
      .replaceAll('آ', 'ا')
      .replaceAll('ى', 'ي')
      .replaceAll('ة', 'ه')
      .replaceAll(RegExp(r'\s+'), ' ');
}

String? cleanFileName(String? name) {
  if (name == null) return null;
  final trimmed = name.trim();
  if (trimmed.isEmpty || trimmed == '.' || trimmed == '/') return null;
  final slash = trimmed.replaceAll('\\', '/');
  final base = slash.split('/').last.trim();
  if (base.isEmpty || base == '.' || base == '..') return null;
  return base;
}

String? fileNameFromUri(String uri) {
  final parsed = Uri.tryParse(uri);
  if (parsed == null || parsed.pathSegments.isEmpty) return null;
  return cleanFileName(Uri.decodeComponent(parsed.pathSegments.last));
}

String? mediaExtension(String? fileName) {
  final name = cleanFileName(fileName);
  if (name == null) return null;
  final dot = name.lastIndexOf('.');
  if (dot <= 0 || dot == name.length - 1) return null;
  final extension = name.substring(dot + 1).toLowerCase();
  if (!RegExp(r'^[a-z0-9]{1,5}$').hasMatch(extension)) return null;
  return extension;
}

/// Keeps Latin filenames readable inside an Arabic layout, while leaving
/// Arabic filenames on the natural right-to-left base direction.
TextDirectionHint fileNameDirection(String name) {
  final hasLatin = RegExp(r'[A-Za-z]').hasMatch(name);
  final hasArabic = RegExp(r'[\u0600-\u06FF]').hasMatch(name);
  if (hasLatin && !hasArabic) return TextDirectionHint.ltr;
  if (hasArabic && !hasLatin) return TextDirectionHint.rtl;
  if (hasLatin && hasArabic) return TextDirectionHint.ltr;
  return TextDirectionHint.inherit;
}

enum TextDirectionHint { ltr, rtl, inherit }
