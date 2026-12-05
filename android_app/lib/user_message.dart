import 'package:flutter/services.dart';

const msgShareUrl = 'مشاركة الروابط غير مدعومة. شارك ملف الصوت أو الفيديو نفسه.';
const msgShareUnsupported = 'صيغة الملف غير مدعومة. شارك ملف صوت أو فيديو مثل mp3 أو m4a أو mp4.';
const msgShareEmpty = 'الملف فارغ.';
const msgShareTooLarge = 'الملف كبير جدًا. جرّب مقطعًا أقصر.';
const msgShareMissing = 'لم يتم استلام ملف وسائط.';
const msgShareNoAudio = 'الملف لا يحتوي على صوت.';
const msgShareInaccessible = 'تعذّر الوصول إلى الملف. أعد المشاركة من التطبيق الأصلي.';
const msgShareCorrupt = 'تعذّر قراءة الملف. جرّب mp3 أو wav أو m4a أو mp4.';
const msgShareCancelled = 'تم إلغاء المعالجة.';
const msgGeneric = 'تعذّر إكمال العملية. جرّب مرة أخرى.';
const msgDeferredBusy = 'سيبدأ التعرّف على الملف بعد انتهاء العملية الحالية.';
const msgDeferredLoading = 'سيبدأ التعرّف بعد اكتمال تجهيز التطبيق.';
const msgDeferredEngine = 'سيبدأ التعرّف على الملف بعد إعادة تجهيز التطبيق.';
const msgPreparingFile = 'جارٍ تجهيز الملف...';
const msgExtractingAudio = 'جارٍ استخراج الصوت...';
const msgAnalyzingRecitation = 'جارٍ تحليل التلاوة...';
const msgRecognizingReciter = 'جارٍ التعرّف على القارئ...';
const msgRecognizingQuran = 'جارٍ تحديد السورة والآية...';
const msgPreparingResult = 'جارٍ تجهيز النتيجة...';

const _prefixes = <String>[
  'StateError: ',
  'Bad state: ',
  'Exception: ',
  'Invalid argument(s): ',
  'ClipRejected: ',
  'PlatformException: ',
];

String userFacingMessage(Object error) {
  if (error is PlatformException) {
    final message = _clean(error.message ?? '');
    if (message.isNotEmpty && !_isTechnical(message)) return message;
    return _fallbackForCode(error.code);
  }
  final message = _clean(error.toString());
  if (message.isNotEmpty && !_isTechnical(message)) return message;
  return msgGeneric;
}

String _clean(String raw) {
  var text = raw.trim();
  var changed = true;
  while (changed && text.isNotEmpty) {
    changed = false;
    for (final prefix in _prefixes) {
      if (text.startsWith(prefix)) {
        text = text.substring(prefix.length).trim();
        changed = true;
      }
    }
  }
  return text;
}

bool _isTechnical(String text) {
  final lower = text.toLowerCase();
  return text.contains('\n') ||
      lower.contains('exception') ||
      lower.contains('java.') ||
      lower.contains('kotlin.') ||
      lower.contains('stack trace') ||
      lower.contains('socketexception') ||
      lower.contains('errno');
}

String _fallbackForCode(String code) {
  switch (code) {
    case 'cancelled':
      return msgShareCancelled;
    case 'no_audio':
      return msgShareNoAudio;
    case 'empty':
      return msgShareEmpty;
    case 'too_large':
      return msgShareTooLarge;
    case 'inaccessible':
    case 'permission':
      return msgShareInaccessible;
    case 'unsupported':
      return msgShareUnsupported;
    case 'url':
      return msgShareUrl;
    case 'corrupted':
    case 'decode':
      return msgShareCorrupt;
    default:
      return msgGeneric;
  }
}
