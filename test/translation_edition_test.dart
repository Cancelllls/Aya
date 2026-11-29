import 'dart:convert';
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:aya_app/models/quran_models.dart';
import 'package:aya_app/models/offline_surahs.dart';
import 'package:aya_app/services/api_service.dart';
import 'package:aya_app/services/local_quran_service.dart';
import 'package:aya_app/services/translation_cache_service.dart';
import 'package:aya_app/services/quran_download_service.dart';
import 'package:aya_app/utils/text_helpers.dart';

void main() {
  group('TranslationEdition model', () {
    test('contains all 8 expected editions', () {
      final ids = availableTranslations.map((e) => e.identifier).toList();
      expect(ids, contains('en.sahih'));
      expect(ids, contains('en.khattab'));
      expect(ids, contains('id.kemenag'));
      expect(ids, contains('ur.jalandhry'));
      expect(ids, contains('fr.hamidullah'));
      expect(ids, contains('tr.diyanet'));
      expect(ids, contains('ru.kuliev'));
      expect(ids, contains('es.cortes'));
    });

    test('en.sahih is marked as bundled', () {
      final sahih = availableTranslations.firstWhere((e) => e.identifier == 'en.sahih');
      expect(sahih.isBundled, isTrue);
      expect(sahih.language, 'en');
      expect(sahih.isRtl, isFalse);
    });

    test('en.khattab has proper CDN filename and LTR direction', () {
      final khattab = availableTranslations.firstWhere((e) => e.identifier == 'en.khattab');
      expect(khattab.isBundled, isFalse);
      expect(khattab.cdnFile, 'en.khattab.json.gz');
      expect(khattab.translator, 'Dr. Mustafa Khattab');
      expect(khattab.isRtl, isFalse);
    });

    test('ur.jalandhry is marked RTL', () {
      final urdu = availableTranslations.firstWhere((e) => e.identifier == 'ur.jalandhry');
      expect(urdu.language, 'ur');
      expect(urdu.isRtl, isTrue);
    });

    test('custom TranslationEdition instantiation', () {
      const edition = TranslationEdition(
        'test.id',
        'Test Name',
        'اسم تجريبي',
        'Test Translator',
        'مترجم تجريبي',
        language: 'tl',
        cdnFile: 'test.json.gz',
      );

      expect(edition.identifier, 'test.id');
      expect(edition.name, 'Test Name');
      expect(edition.nameAr, 'اسم تجريبي');
      expect(edition.translator, 'Test Translator');
      expect(edition.translatorAr, 'مترجم تجريبي');
      expect(edition.language, 'tl');
      expect(edition.isRtl, isFalse);
      expect(edition.cdnFile, 'test.json.gz');
      expect(edition.isBundled, isFalse);
    });
  });

  group('TranslationCacheService memory caching', () {
    test('cacheAyah and getFromMemory store and retrieve correctly', () {
      final service = TranslationCacheService.instance;
      service.cacheAyah('en.khattab', 1, 1, 'In the Name of Allah—the Most Compassionate, Most Merciful.');

      final cached = service.getFromMemory('en.khattab', 1, 1);
      expect(cached, 'In the Name of Allah—the Most Compassionate, Most Merciful.');

      final notFound = service.getFromMemory('en.khattab', 1, 2);
      expect(notFound, isNull);
    });

    test('gzip decode process correctly parses translation JSON structure', () {
      final originalMap = {
        '1:1': 'In the Name of Allah—the Most Compassionate, Most Merciful.',
        '1:2': 'All praise is for Allah—Lord of all worlds,',
      };
      final jsonString = jsonEncode(originalMap);
      final uncompressedBytes = utf8.encode(jsonString);
      final compressedBytes = gzip.encode(uncompressedBytes);

      // Verify decompression
      final decompressed = gzip.decode(compressedBytes);
      final decodedString = utf8.decode(decompressed);
      final parsed = jsonDecode(decodedString) as Map<String, dynamic>;

      expect(parsed.length, 2);
      expect(parsed['1:1'], originalMap['1:1']);
      expect(parsed['1:2'], originalMap['1:2']);
    });
  });

  group('TafsirEdition bundled & download service tests', () {
    test('availableTafsirs has accurate bundled and online editions', () {
      expect(availableTafsirs.length, 9);
      final bundled = availableTafsirs.where((e) => e.isBundled).map((e) => e.identifier).toSet();
      expect(bundled, containsAll(['ar.muyassar', 'ar.jalalayn', 'ar.saddi', 'en.ibnkathir']));
    });

    test('cancelTranslationDownload resets downloading state', () {
      final service = QuranDownloadService.instance;
      service.cancelTranslationDownload();
      expect(service.isDownloadingTranslation, isFalse);
      expect(service.downloadingTranslationEdition, isNull);
      expect(service.translationDownloadProgress, 0.0);
    });

    test('binary Tafsir language selection strictly filters by ar or en', () {
      final arOnly = availableTafsirs.where((e) => e.language == 'ar').toList();
      final enOnly = availableTafsirs.where((e) => e.language == 'en').toList();

      expect(arOnly.isNotEmpty, isTrue);
      expect(enOnly.isNotEmpty, isTrue);
      expect(arOnly.every((e) => e.language == 'ar'), isTrue);
      expect(enOnly.every((e) => e.language == 'en'), isTrue);

      // Verify no overlap and all editions belong to either ar or en
      expect(arOnly.length + enOnly.length, availableTafsirs.length);
      for (final t in arOnly) {
        expect(enOnly.contains(t), isFalse);
      }
    });

    test('allOfflineSurahs provides valid Arabic and English names for 114 Surahs', () {
      expect(allOfflineSurahs.length, 114);
      for (int i = 0; i < 114; i++) {
        final surah = allOfflineSurahs[i];
        expect(surah.number, i + 1);
        expect(surah.name.isNotEmpty, isTrue);
        expect(surah.englishName.isNotEmpty, isTrue);
      }
    });

    test('cleanTranslationText removes HTML tags and entities', () {
      // Clear Quran format check
      expect(cleanTranslationText('<i>Alif-Lãm-Mĩm.</i>'), 'Alif-Lãm-Mĩm.');
      expect(
        cleanTranslationText('<b>Indeed</b>, Allah is with the <i>patient</i>.'),
        'Indeed, Allah is with the patient.',
      );
      expect(
        cleanTranslationText('Text with &quot;quotes&quot; and &#39;apostrophe&#39; and &amp; ampersand'),
        'Text with "quotes" and \'apostrophe\' and & ampersand',
      );
      expect(
        cleanTranslationText('<footnote id="1">Note</footnote><sup>1</sup> Guidance for the God-fearing.'),
        'Guidance for the God-fearing.',
      );
      expect(cleanTranslationText(''), '');
    });

    test('authentic Riwayat scripts and bundled compressed Tafsir assets load cleanly', () async {
      TestWidgetsFlutterBinding.ensureInitialized();

      for (final script in const [
        'warsh',
        'qaloon',
        'shuba',
        'duri',
        'susi',
        'bazzi',
        'qunbul',
      ]) {
        final ayahs = await LocalQuranService.getSurahAyahs(1, script);
        expect(ayahs, hasLength(7), reason: '$script must load Al-Fatihah');
      }

      // Verify Qira'at are distinct genuine scripts, never duplicates
      final qaloon1 = await LocalQuranService.getSurahAyahs(1, 'qaloon');
      final shuba1 = await LocalQuranService.getSurahAyahs(1, 'shuba');
      final susi1 = await LocalQuranService.getSurahAyahs(1, 'susi');
      expect(qaloon1[3].text, isNot(equals(shuba1[3].text)));
      expect(susi1[3].text, contains('مَّلِكِ'));

      for (final edition in availableTafsirs.where(
        (e) => e.isBundled && e.identifier != 'ar.muyassar',
      )) {
        final assetId = ApiService.resolveBundledTafsirAssetId(edition.identifier);
        final bytes = await rootBundle.load('assets/tafsir/$assetId.json.gz');
        final raw = utf8.decode(gzip.decode(bytes.buffer.asUint8List()));
        final decoded = jsonDecode(raw) as Map<String, dynamic>;
        final surah1 = decoded.containsKey('_map')
            ? decoded['_map']['1']
            : decoded['1'];
        expect(
          surah1,
          isA<Map<String, dynamic>>(),
          reason: '${edition.identifier} ($assetId) must contain Surah 1',
        );
      }

      final preAdhanBytes = await rootBundle.load(
        'assets/audio/adhan/prayer_reminder_call.mp3',
      );
      expect(preAdhanBytes.lengthInBytes, greaterThan(0));
    });
  });
}


