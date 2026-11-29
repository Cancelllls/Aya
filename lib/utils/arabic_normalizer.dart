/// Remove Arabic diacritics and normalize Uthmani orthography for search.
///
/// Normalizes:  هۦم              → هيم (Uthmani صغرى يا in إبراهيم)
///              وٰة / ربوٰا      → اة / ربا (Uthmani صلوٰة/زكوٰة/حيوٰة/ربوٰا)
///              يَٰ...           → يا ... (Uthmani fused vocative prefix)
///              ىٰ               → ي (ألف مقصورة + ألف خنجرية in موسى/عيسى)
///              ٰ (dagger alif)  → ا (العٰلمين → العالمين, الصرٰط → الصراط)
///              أ إ آ ٱ / ؤ / ئ / ء → ا / و / ي / empty consistently
///              ة / ى            → ه / ي
///              Rasm/MSA silent-alif variants (الرحمان↔الرحمن, إلاه↔إله, ذالك↔ذلك, هاذا↔هذا, لاكن↔لكن, السموات↔السماوات)
String stripTashkeel(String input) {
  var result = input.replaceAll('ـ', '').replaceAll('\ufeff', '');
  result = result.replaceAll('\u0647\u06E6', '\u0647\u064A');
  result = result.replaceAll(RegExp(r'و\u064E?\u0670ة'), 'اة');
  result = result
      .replaceAll('الربو\u0670ا', 'الربا')
      .replaceAll('ربو\u0670ا', 'ربا');
  result = result.replaceAllMapped(
    RegExp(r'(^|\s)ي\u064E?\u0670[\u0653\u06E4]?'),
    (m) => '${m[1]}يا ',
  );
  result = result.replaceAll('\u0649\u0670', 'ي');
  result = result.replaceAll('\u0670', 'ا');
  result = result.replaceAll(RegExp(r'[\u064B-\u065F\u06D6-\u06ED]'), '');
  result = result
      .replaceAll(RegExp(r'[أإآٱ]'), 'ا')
      .replaceAll('ؤ', 'و')
      .replaceAll('ئ', 'ي')
      .replaceAll('ءي', 'يي')
      .replaceAll('ء', '')
      .replaceAll('ة', 'ه')
      .replaceAll('ى', 'ي');
  while (result.contains('اا')) {
    result = result.replaceAll('اا', 'ا');
  }
  result = result
      .replaceAll('الرحمان', 'الرحمن')
      .replaceAll('رحمان', 'رحمن')
      .replaceAll('الاه', 'اله')
      .replaceAll('هاذه', 'هذه')
      .replaceAll('هاذا', 'هذا')
      .replaceAll('هاولاي', 'هولاي')
      .replaceAll('ذالك', 'ذلك')
      .replaceAll('لاكن', 'لكن')
      .replaceAll('السموت', 'السماوات')
      .replaceAll('سموات', 'سماوات');
  return result.replaceAll(RegExp(r'\s+'), ' ').trim();
}
