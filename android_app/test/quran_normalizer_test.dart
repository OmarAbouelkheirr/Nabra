import 'package:flutter_test/flutter_test.dart';
import 'package:min_qari/engine/quran/quran_normalizer.dart';

void main() {
  test('removes diacritics, Quranic annotation marks, tatweel, and digits', () {
    const raw = 'ٱلْحَمْدُ لِلَّهِ رَبِّ ٱلْعَٰلَمِينَ ١٢٣ ـ ۝';
    expect(normalizeQuranStrict(raw), 'الحمد لله رب العلمين');
  });

  test('normalizes Alef variants, Alef Wasla, Alef Maksura, Ta Marbuta, and zero-width chars', () {
    const raw = 'أَإِآٱ\u200B هُدَىٰ رَحْمَةً\u200F   مُؤْمِنُونَ';
    expect(normalizeQuranStrict(raw), 'اااا هدي رحمه مومنون');
  });

  test('rejoins lone alif or ya split by Uthmani open tanween', () {
    expect(normalizeQuranStrict('هُدࣰ ى لِّلْمُتَّقِينَ'), 'هدي للمتقين');
  });

  test('is deterministic and idempotent', () {
    const samples = [
      'بِسْمِ ٱللَّهِ ٱلرَّحْمَٰنِ ٱلرَّحِيمِ',
      'قُلْ هُوَ ٱللَّهُ أَحَدٌ',
      '▁الحمد▁لله▁رب▁العلمين',
      '  إِذْ   نَادَىٰ   رَبَّهُۥ   نِدَآءً   خَفِيًّا  ',
    ];
    for (final s in samples) {
      final once = normalizeQuranStrict(s);
      final twice = normalizeQuranStrict(once);
      expect(twice, once);
    }
  });

  test('preserves meaningful letter distinctions (sin vs sad, dal vs dad, ha vs hha)', () {
    expect(normalizeQuranStrict('سار'), isNot(normalizeQuranStrict('صار')));
    expect(normalizeQuranStrict('درب'), isNot(normalizeQuranStrict('ضرب')));
    expect(normalizeQuranStrict('حرم'), isNot(normalizeQuranStrict('هرم')));
  });

  test('relaxed skeleton removes alif and hamza for Uthmani/Imlai tolerance', () {
    expect(skeletonQuranWord('العالمين'), skeletonQuranWord('العلمين'));
    expect(skeletonQuranWord('الصلاة'), isNot(skeletonQuranWord('الزكاة')));
  });
}
