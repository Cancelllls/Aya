import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

enum TajweedRuleType {
  ghunnah,
  qalqalah,
  ikhfa,
  idgham,
  iqlab,
  madd,
}

class TajweedRuleInfo {
  final TajweedRuleType type;
  final String nameAr;
  final String nameEn;
  final String descriptionAr;
  final String descriptionEn;
  final String exampleAr;
  final Color color;

  const TajweedRuleInfo({
    required this.type,
    required this.nameAr,
    required this.nameEn,
    required this.descriptionAr,
    required this.descriptionEn,
    this.exampleAr = '',
    required this.color,
  });

  static const Map<TajweedRuleType, TajweedRuleInfo> rules = {
    TajweedRuleType.ghunnah: TajweedRuleInfo(
      type: TajweedRuleType.ghunnah,
      nameAr: 'غنة',
      nameEn: 'Ghunnah',
      descriptionAr: 'صوت يخرج من الخيشوم ملازم للنون والميم المشددتين (بمقدار حركتين).',
      descriptionEn: 'Nasal sound from the nasal passage held for 2 beats on doubled Nun (نّ) or Mim (مّ).',
      exampleAr: 'إِنَّ • ثُمَّ • مِمَّا',
      color: Color(0xFFFF4081),
    ),
    TajweedRuleType.qalqalah: TajweedRuleInfo(
      type: TajweedRuleType.qalqalah,
      nameAr: 'قلقلة',
      nameEn: 'Qalqalah',
      descriptionAr: 'اضطراب الصوت عند النطق بأحد حروف (ق ط ب ج د) حال سكونها الأصلي أو العارض.',
      descriptionEn: 'Echoing bounce when pronouncing (ق، ط، ب، ج، د) with a true Sukun or when pausing upon them.',
      exampleAr: 'يَقْطَعُونَ • لَمْ يَلِدْ • قُلْ هُوَ اللَّهُ أَحَدٌ',
      color: Color(0xFF29B6F6),
    ),
    TajweedRuleType.ikhfa: TajweedRuleInfo(
      type: TajweedRuleType.ikhfa,
      nameAr: 'إخفاء حقيقي',
      nameEn: 'Ikhfa Haqiqi',
      descriptionAr: 'النطق بالنون الساكنة أو التنوين بصفة بين الإظهار والإدغام مع غنة عند ١٥ حرفاً (ص ذ ث ك ج ش ق س د ط ز ف ت ض ظ).',
      descriptionEn: 'Concealing Nun Sakinah or Tanween with 2-beat nasalization before 15 letters (ص ذ ث ك ج ش ق س د ط ز ف ت ض ظ).',
      exampleAr: 'مِن قَبْلِكَ • أُنزِلَ • رِيحًا صَرْصَرًا',
      color: Color(0xFF26A69A),
    ),
    TajweedRuleType.idgham: TajweedRuleInfo(
      type: TajweedRuleType.idgham,
      nameAr: 'إدغام',
      nameEn: 'Idgham',
      descriptionAr: 'إدخال النون الساكنة أو التنوين عند التقاء حروف (ي ر م ل و ن) من كلمتين: بغنة في (ينمو) وبغير غنة في (ل ر)، ويُستثنى الإظهار المطلق (الدنيا، بنيان، قنوان، صنوان).',
      descriptionEn: 'Merging Nun Sakinah or Tanween across words into (ي ر م ل و ن): with Ghunnah in (ينمو) and without Ghunnah in (ل ر); excludes intra-word Izhar Mutlaq.',
      exampleAr: 'مَن يَعْمَلْ • هُدًى لِّلْمُتَّقِينَ • مِّن رَّبِّهِمْ',
      color: Color(0xFF66BB6A),
    ),
    TajweedRuleType.iqlab: TajweedRuleInfo(
      type: TajweedRuleType.iqlab,
      nameAr: 'إقلاب',
      nameEn: 'Iqlab',
      descriptionAr: 'قلب النون الساكنة أو التنوين ميماً مخفاة بغنة بمقدار حركتين عند التقائها بحرف الباء (ب).',
      descriptionEn: 'Turning Nun Sakinah or Tanween into a concealed Mim with 2-beat Ghunnah before Ba (ب).',
      exampleAr: 'مِنۢ بَعْدِ • سَمِيعٌۢ بَصِيرٌ',
      color: Color(0xFFFFB74D),
    ),
    TajweedRuleType.madd: TajweedRuleInfo(
      type: TajweedRuleType.madd,
      nameAr: 'مد (فوق الطبيعي)',
      nameEn: 'Madd (4–6 Beats)',
      descriptionAr: 'إطالة الصوت الزائد (٤ إلى ٦ حركات) على حروف المد الموسومة بعلامة المد (ٓ) عند الهمز أو السكون (المتصل والمنفصل واللازم).',
      descriptionEn: 'Extended elongation (4–6 beats) marked by Maddah (ٓ / آ) before Hamza or Sukun (Muttasil, Munfasil, Lazim).',
      exampleAr: 'جَآءَ • بِمَآ أُنزِلَ • الضَّآلِّينَ',
      color: Color(0xFFAB47BC),
    ),
  };
}

class TajweedService {
  static const String _qalqalahLetters = 'قطبجد';
  static const String _idghamLetters = 'يرملون';
  static const String _ikhfaLetters = 'صذثكجشقسدطزفتضظ';

  static bool _isCombiningMark(int codeUnit) {
    return (codeUnit >= 0x064B && codeUnit <= 0x065F) ||
        codeUnit == 0x0670 ||
        (codeUnit >= 0x06D6 && codeUnit <= 0x06ED);
  }

  /// Splits text into grapheme clusters `[baseChar + attached combining marks]`.
  /// Never detaches diacritics or maddah marks onto standalone spans.
  static List<String> _clusterize(String text) {
    final clusters = <String>[];
    final runes = text.runes.toList();
    int i = 0;
    while (i < runes.length) {
      final buf = StringBuffer()..writeCharCode(runes[i]);
      i++;
      while (i < runes.length && _isCombiningMark(runes[i])) {
        buf.writeCharCode(runes[i]);
        i++;
      }
      clusters.add(buf.toString());
    }
    return clusters;
  }

  static String _baseChar(String cluster) =>
      cluster.isEmpty ? '' : String.fromCharCode(cluster.runes.first);

  static bool _hasTanween(String cluster) {
    return cluster.contains('\u064B') ||
        cluster.contains('\u064C') ||
        cluster.contains('\u064D');
  }

  static bool _hasVowelOrShaddah(String cluster) {
    return cluster.contains('\u064E') ||
        cluster.contains('\u064F') ||
        cluster.contains('\u0650') ||
        cluster.contains('\u0651') ||
        _hasTanween(cluster);
  }

  static bool _isArabicLetter(String base) {
    if (base.isEmpty) return false;
    final c = base.runes.first;
    return (c >= 0x0621 && c <= 0x064A) || c == 0x0671;
  }

  static int? _nextLetterClusterIndex(List<String> clusters, int fromIndex) {
    for (int j = fromIndex + 1; j < clusters.length; j++) {
      final b = _baseChar(clusters[j]);
      if (b.trim().isEmpty) continue;
      // Skip waqf marks / standalone madd/end marks
      if (!_isArabicLetter(b)) continue;
      // Skip silent carrier alif/ya without harakat right after tanween Fath (`مرضًۭا`, `هُدًۭى`).
      if ((b == 'ا' || b == 'ى') &&
          !clusters[j].contains('\u064E') &&
          !clusters[j].contains('\u064F') &&
          !clusters[j].contains('\u0650') &&
          !clusters[j].contains('\u0651')) {
        // Peek ahead: if another letter follows soon, skip silent carrier.
        final basePrev = _baseChar(clusters[fromIndex]);
        if (basePrev != 'ن' && _hasTanween(clusters[fromIndex])) {
          continue;
        }
      }
      return j;
    }
    return null;
  }

  /// Parses Hafs Uthmani Arabic verse text and converts it into grapheme-safe styled spans.
  static List<InlineSpan> buildSpans({
    required String text,
    required TextStyle baseStyle,
    required BuildContext context,
    required bool isEnabled,
    GestureRecognizer? ayahRecognizer,
  }) {
    if (!isEnabled || text.isEmpty) {
      return [TextSpan(text: text, style: baseStyle, recognizer: ayahRecognizer)];
    }

    final clusters = _clusterize(text);
    final spans = <InlineSpan>[];
    final StringBuffer normalBuf = StringBuffer();

    void flushNormal() {
      if (normalBuf.isNotEmpty) {
        spans.add(TextSpan(
          text: normalBuf.toString(),
          style: baseStyle,
          recognizer: ayahRecognizer,
        ));
        normalBuf.clear();
      }
    }

    for (int i = 0; i < clusters.length; i++) {
      final cluster = clusters[i];
      final base = _baseChar(cluster);

      if (base.trim().isEmpty) {
        normalBuf.write(cluster);
        continue;
      }

      TajweedRuleType? matchedRule;

      // 1. Ghunnah: نّ or مّ (always with shaddah, entire cluster stays intact)
      if ((base == 'ن' || base == 'م') && cluster.contains('\u0651')) {
        matchedRule = TajweedRuleType.ghunnah;
      }

      // 2. Nun Sakinah / Tanween rules: Iqlab, Idgham, Ikhfa
      final isTanween = _hasTanween(cluster);
      final hasIqlabMark = cluster.contains('\u06E2') || cluster.contains('\u06ED');
      final isNunWithoutVowel = base == 'ن' && !_hasVowelOrShaddah(cluster);

      if (matchedRule == null && (isNunWithoutVowel || isTanween)) {
        final nextIdx = _nextLetterClusterIndex(clusters, i);
        final nextBase = nextIdx != null ? _baseChar(clusters[nextIdx]) : '';
        final crossesSpace = nextIdx != null &&
            clusters.sublist(i + 1, nextIdx).any((c) => _baseChar(c).trim().isEmpty);

        // Require explicit sukun/iqlab mark OR an adjacent following Arabic letter for bare Nun
        // so a trailing isolated 'ن' without diacritics is not misclassified.
        final validBareNunSakinah = isNunWithoutVowel &&
            (cluster.contains('\u0652') ||
                cluster.contains('\u06E1') ||
                hasIqlabMark ||
                (nextBase.isNotEmpty && _isArabicLetter(nextBase)));

        if (isTanween || validBareNunSakinah) {
          if (nextBase == 'ب') {
            matchedRule = TajweedRuleType.iqlab;
          } else if (_idghamLetters.contains(nextBase)) {
            // Idgham of Nun Sakinah/Tanween into يرملون occurs only across words (never intra-word Izhar Mutlaq).
            if (isTanween || crossesSpace) {
              matchedRule = TajweedRuleType.idgham;
            }
          } else if (_ikhfaLetters.contains(nextBase)) {
            matchedRule = TajweedRuleType.ikhfa;
          } else if (hasIqlabMark && nextBase.isEmpty) {
            matchedRule = TajweedRuleType.iqlab;
          }
        }
      }

      // 3. Qalqalah: ق ط ب ج د with true sukun (not assimilated before shaddah-assimilated homorganic next letter)
      if (matchedRule == null &&
          _qalqalahLetters.contains(base) &&
          (cluster.contains('\u0652') || cluster.contains('\u06E1'))) {
        matchedRule = TajweedRuleType.qalqalah;
      }

      // 4. Madd (4-6 beats): آ, ٓ (U+0653), or ۤ (U+06E4) — never plain dagger alif ٰ
      if (matchedRule == null &&
          (base == 'آ' || cluster.contains('\u0653') || cluster.contains('\u06E4'))) {
        matchedRule = TajweedRuleType.madd;
      }

      if (matchedRule != null) {
        flushNormal();
        spans.add(_buildRuleSpan(
          text: cluster,
          baseStyle: baseStyle,
          rule: TajweedRuleInfo.rules[matchedRule]!,
          context: context,
          ayahRecognizer: ayahRecognizer,
        ));
      } else {
        normalBuf.write(cluster);
      }
    }

    flushNormal();
    return spans;
  }

  static TextSpan _buildRuleSpan({
    required String text,
    required TextStyle baseStyle,
    required TajweedRuleInfo rule,
    required BuildContext context,
    GestureRecognizer? ayahRecognizer,
  }) {
    // If we have an ayah tap recognizer, use it (so tapping a colored letter
    // triggers the ayah action sheet, not the Tajweed info sheet).
    // The Tajweed info sheet is accessible from within the ayah action sheet.
    return TextSpan(
      text: text,
      style: baseStyle.copyWith(
        color: rule.color,
        fontWeight: FontWeight.bold,
      ),
      recognizer: ayahRecognizer,
    );
  }
}
