import 'package:http/http.dart' as http;
import 'offline_prayer_service.dart';
import 'dart:convert';
import 'dart:io';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:geolocator/geolocator.dart';
import 'package:geocoding/geocoding.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter/foundation.dart' show debugPrint;

import '../models/quran_models.dart';
import '../models/prayer_models.dart';
import 'database_service.dart';
import 'translation_service.dart';
import 'translation_cache_service.dart';
import '../utils/text_helpers.dart';

/// Service handling network calls for prayer times and Quran data.
/// Uses primary free APIs with graceful fallbacks.
class ApiService {
  /// Flavor detection: 'fdroid' or 'play'.
  /// Defaults to 'fdroid' for 100% open-source privacy compliance.
  static const String appFlavor = String.fromEnvironment(
    'FLAVOR',
    defaultValue: 'fdroid',
  );

  // ─── Prayer Times ────────────────────────────────────────────────────────
  static Future<PrayerTimeData> fetchPrayerTimes({
    required double latitude,
    required double longitude,
    required int method,
    required int school,
    int latitudeAdjustmentMethod = 3,
    int midnightMode = 0,
    int adjustment = 0,
    double? customFajr,
    double? customIsha,
  }) async {
    return OfflinePrayerService.getPrayerTimes(
      latitude: latitude,
      longitude: longitude,
      method: method,
      school: school,
      customFajr: customFajr,
      customIsha: customIsha,
    );
  }

  // ─── Quran Data & Caching ────────────────────────────────────────────────
  static Future<void> migrateCacheToFiles() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final keys = prefs.getKeys().toList();
      final dir = await getApplicationDocumentsDirectory();
      bool migrated = false;
      for (final key in keys) {
        if (key.startsWith('cached_surah_') ||
            key.startsWith('cached_tafsir_')) {
          final value = prefs.getString(key);
          if (value != null) {
            final file = File('${dir.path}/$key.json');
            await file.writeAsString(value);
          }
          await prefs.remove(key);
          migrated = true;
        }
      }
      if (migrated) {
        debugPrint("Migrated large JSONs from SharedPreferences to Files.");
      }
    } catch (_) {}
  }

  static Future<List<Surah>> fetchSurahList() async {
    final db = await DatabaseService.getInstance();
    final data = await db.getSurahs();
    return data.map((e) => Surah.fromJson(e)).toList();
  }

  static Future<List<Ayah>> fetchSurahDetails(
    int surahNumber, {
    String tafsirEdition = 'ar.muyassar',
    String? translationEdition,
  }) async {
    final db = await DatabaseService.getInstance();
    // Exclude tafsir from initial load — it's the single largest column.
    // Tafsir is lazy-loaded when the user switches to tafsir mode.
    final ayahsRaw = await db.getAyahsForSurah(surahNumber);

    Map<int, String>? extraTranslations;
    if (translationEdition != null && translationEdition != 'en.sahih') {
      extraTranslations = await db.getExtraTranslationsForSurah(
        surahNumber,
        translationEdition,
      );
      if (extraTranslations.isEmpty) {
        try {
          await TranslationCacheService.instance.downloadFromCdn(
            translationEdition,
          );
          extraTranslations = await db.getExtraTranslationsForSurah(
            surahNumber,
            translationEdition,
          );
        } catch (_) {}
      }
    }

    final list = <Ayah>[];
    for (var row in ayahsRaw) {
      final ayahNum = row['ayah_number'] as int? ?? 0;
      final transText =
          (extraTranslations != null &&
              extraTranslations.containsKey(ayahNum) &&
              extraTranslations[ayahNum]!.isNotEmpty)
          ? extraTranslations[ayahNum]!
          : (row['text_english'] as String? ?? '');
      final ayah = Ayah(
        number: row['global_number'] as int? ?? 0,
        numberInSurah: ayahNum,
        text: Ayah.cleanBasmalah(
          row['text_arabic'] as String? ?? '',
          ayahNum,
          row['global_number'] as int? ?? 0,
        ),
        translation: cleanTranslationText(transText),
        juz: row['juz'] as int? ?? 0,
        hizb: row['hizb'] as int? ?? 0,
        tafseer: '',
      );
      list.add(ayah);
    }

    return list;
  }

  /// Fetch a single Ayah's text and translation

  /// Clean HTML tags and common entities from Tafsir text without gluing adjacent words.
  static String _cleanTafsirHtml(String raw) {
    final stripped = raw
        .replaceAll(
          RegExp(r'<sup[^>]*>.*?</sup>', caseSensitive: false, dotAll: true),
          '',
        )
        .replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), '\n')
        .replaceAll(
          RegExp(
            r'</(?:p|div|h[1-6]|li|blockquote|section|tr)>',
            caseSensitive: false,
          ),
          '\n',
        )
        .replaceAll(RegExp(r'<[^>]*>'), ' ')
        .replaceAll('&quot;', '"')
        .replaceAll('&#39;', "'")
        .replaceAll('&apos;', "'")
        .replaceAll('&amp;', '&')
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&nbsp;', ' ');
    return stripped
        .split('\n')
        .map((line) => line.replaceAll(RegExp(r'[ \t]{2,}'), ' ').trim())
        .where((line) => line.isNotEmpty)
        .join('\n')
        .replaceAll(RegExp(r'\n{3,}'), '\n\n')
        .trim();
  }

  /// Authoritative Quran.com / QDC tafsir resource IDs (verified via /resources/tafsirs).
  static const Map<String, int> _tafsirResourceIds = {
    'ar.muyassar': 16,
    'ar.saddi': 91,
    'ar.ibnkathir': 14,
    'ar.qurtubi': 90,
    'ar.waseet': 93,
    'ar.baghawi': 94,
    'en.ibnkathir': 169,
    'en.maarif': 168,
  };

  static const Set<String> _bundledTafsirIds = {
    'ar.jalalayn',
    'ar.saddi',
    'en.ibnkathir',
  };

  /// Fetch tafsir text for a surah and merge into existing [ayahs] list.
  static Future<void> fetchTafsirForSurah(
    int surahNumber,
    List<Ayah> ayahs, {
    String tafsirEdition = 'ar.muyassar',
  }) async {
    final db = await DatabaseService.getInstance();
    if (tafsirEdition == 'ar.muyassar') {
      final rows = await db.getTafsirForSurah(surahNumber);
      final lookup = <int, String>{};
      for (final r in rows) {
        lookup[r['ayah_number'] as int] = (r['tafsir'] as String?) ?? '';
      }
      for (final a in ayahs) {
        a.tafseer = lookup[a.numberInSurah] ?? '';
      }
      return;
    }

    if (_bundledTafsirIds.contains(tafsirEdition)) {
      await _ensureBundledTafsirLoaded(tafsirEdition);
      for (final a in ayahs) {
        final txt = _lookupBundledTafsir(
          tafsirEdition,
          surahNumber,
          a.numberInSurah,
        );
        if (txt.isNotEmpty) {
          a.tafseer = txt;
        }
      }
      if (tafsirEdition != 'en.ibnkathir' || surahNumber != 105) {
        return;
      }
    }

    // Online editions: check cached SQLite entries first, then try a single chapter request.
    final missingAyahs = <Ayah>[];
    for (final a in ayahs) {
      final cached = await db.getExtraTafsir(
        tafsirEdition,
        surahNumber,
        a.numberInSurah,
      );
      if (cached != null && cached.isNotEmpty) {
        a.tafseer = cached;
      } else {
        missingAyahs.add(a);
      }
    }
    if (missingAyahs.isEmpty || (tafsirEdition == 'en.ibnkathir' && surahNumber == 105)) {
      return;
    }

    final tId = _tafsirResourceIds[tafsirEdition];
    if (tId != null) {
      try {
        final url = Uri.parse(
          'https://api.qurancdn.com/api/qdc/tafsirs/$tId/by_chapter/$surahNumber?per_page=300',
        );
        final res = await http.get(url).timeout(const Duration(seconds: 6));
        if (res.statusCode == 200) {
          final data = jsonDecode(res.body) as Map<String, dynamic>;
          final items = data['tafsirs'] as List<dynamic>? ?? [];
          final byAyah = <int, String>{};
          for (final item in items) {
            final vk = item['verse_key'] as String? ?? '';
            final parts = vk.split(':');
            if (parts.length == 2) {
              final numAyah = int.tryParse(parts[1]);
              final cleaned = _cleanTafsirHtml(item['text'] as String? ?? '');
              if (numAyah != null && cleaned.isNotEmpty) {
                byAyah[numAyah] = cleaned;
              }
            }
          }
          String lastText = '';
          for (final a in ayahs) {
            final t = byAyah[a.numberInSurah] ?? lastText;
            if (byAyah.containsKey(a.numberInSurah)) {
              lastText = byAyah[a.numberInSurah]!;
            }
            if (t.isNotEmpty) {
              a.tafseer = t;
              _setTafsirCache('$tafsirEdition:$surahNumber:${a.numberInSurah}', t);
              await db.saveExtraTafsir(tafsirEdition, surahNumber, a.numberInSurah, t);
            }
          }
        }
      } catch (_) {}
    }
  }

  static final Map<String, String> _tafsirMemoryCache = {};
  static final Map<String, Map<String, dynamic>> _bundledTafsirAssetCache = {};
  static const int _maxTafsirCacheEntries = 500;
  static const int _maxBundledTafsirAssetEntries = 3;

  static void _setTafsirCache(String key, String text) {
    if (_tafsirMemoryCache.length >= _maxTafsirCacheEntries) {
      _tafsirMemoryCache.remove(_tafsirMemoryCache.keys.first);
    }
    _tafsirMemoryCache[key] = text;
  }

  static String resolveBundledTafsirAssetId(String editionId) => editionId;

  static Future<void> _ensureBundledTafsirLoaded(String editionId) async {
    final effectiveId = resolveBundledTafsirAssetId(editionId);
    if (_bundledTafsirAssetCache.containsKey(effectiveId)) return;
    try {
      if (_bundledTafsirAssetCache.length >= _maxBundledTafsirAssetEntries) {
        _bundledTafsirAssetCache.remove(_bundledTafsirAssetCache.keys.first);
      }
      String jsonStr;
      try {
        final bytes = await rootBundle.load('assets/tafsir/$effectiveId.json.gz');
        jsonStr = utf8.decode(gzip.decode(bytes.buffer.asUint8List()));
      } catch (_) {
        jsonStr = await rootBundle.loadString('assets/tafsir/$effectiveId.json');
      }
      _bundledTafsirAssetCache[effectiveId] =
          jsonDecode(jsonStr) as Map<String, dynamic>;
    } catch (_) {}
  }

  static String _lookupBundledTafsir(
    String editionId,
    int surahNumber,
    int ayahNumber,
  ) {
    final effectiveId = resolveBundledTafsirAssetId(editionId);
    final root = _bundledTafsirAssetCache[effectiveId];
    if (root == null) return '';

    final pool = root['_pool'] as List<dynamic>?;
    final map = root['_map'] as Map<String, dynamic>?;
    if (pool != null && map != null) {
      final surahMap = map[surahNumber.toString()] as Map<String, dynamic>?;
      final idx = surahMap?[ayahNumber.toString()] as int?;
      if (idx != null && idx >= 0 && idx < pool.length) {
        return (pool[idx] as String? ?? '').trim();
      }
      return '';
    }

    final surahData = root[surahNumber.toString()] as Map<String, dynamic>?;
    if (surahData != null) {
      return (surahData[ayahNumber.toString()] as String? ?? '').trim();
    }
    return '';
  }

  static Future<String> _loadFromBundledTafsirAsset(
    String editionId,
    int surahNumber,
    int ayahNumber,
  ) async {
    if (!_bundledTafsirIds.contains(editionId)) return '';
    await _ensureBundledTafsirLoaded(editionId);
    return _lookupBundledTafsir(editionId, surahNumber, ayahNumber);
  }

  /// Fetch specific Tafsir text for a single Ayah given an edition ID.
  static Future<String> fetchTafsirTextForAyah(
    String editionId,
    int surahNumber,
    int ayahNumber,
  ) async {
    final cacheKey = '$editionId:$surahNumber:$ayahNumber';
    if (_tafsirMemoryCache.containsKey(cacheKey)) {
      return _tafsirMemoryCache[cacheKey]!;
    }

    final db = await DatabaseService.getInstance();

    // 1. Check local bundled Tafsir for ar.muyassar
    if (editionId == 'ar.muyassar') {
      final text = await db.getTafsirForAyah(surahNumber, ayahNumber);
      if (text.isNotEmpty) {
        _setTafsirCache(cacheKey, text);
        return text;
      }
    }

    // 2. Check bundled compressed Tafsir asset (ar.jalalayn, ar.saddi, en.ibnkathir)
    final assetText = await _loadFromBundledTafsirAsset(
      editionId,
      surahNumber,
      ayahNumber,
    );
    if (assetText.isNotEmpty) {
      _setTafsirCache(cacheKey, assetText);
      return assetText;
    }

    // QDC upstream incorrectly serves Surah Al-Humazah under Surah 105 in en.ibnkathir.
    if (editionId == 'en.ibnkathir' && surahNumber == 105) {
      return 'Surah Al-Fil abridged commentary is unavailable in this English edition.';
    }

    // 3. Check offline extra_tafsirs SQLite cache table
    final offlineText = await db.getExtraTafsir(
      editionId,
      surahNumber,
      ayahNumber,
    );
    if (offlineText != null && offlineText.isNotEmpty) {
      _setTafsirCache(cacheKey, offlineText);
      return offlineText;
    }

    // 4. Fetch on-demand from authoritative API with auto-caching into SQLite
    final isEnglishEdition = editionId.startsWith('en.');
    try {
      if (editionId == 'ar.jalalayn') {
        final url = Uri.parse(
          'https://api.alquran.cloud/v1/ayah/$surahNumber:$ayahNumber/ar.jalalayn',
        );
        final res = await http.get(url).timeout(const Duration(seconds: 5));
        if (res.statusCode == 200) {
          final data = jsonDecode(res.body);
          final cleanText = _cleanTafsirHtml(data['data']?['text'] as String? ?? '');
          if (cleanText.isNotEmpty) {
            _setTafsirCache(cacheKey, cleanText);
            await db.saveExtraTafsir(editionId, surahNumber, ayahNumber, cleanText);
            return cleanText;
          }
        }
      } else {
        final tId = _tafsirResourceIds[editionId] ?? (isEnglishEdition ? 169 : 16);
        final url = Uri.parse(
          'https://api.qurancdn.com/api/qdc/tafsirs/$tId/by_ayah/$surahNumber:$ayahNumber',
        );
        final res = await http.get(url).timeout(const Duration(seconds: 5));
        if (res.statusCode == 200) {
          final data = jsonDecode(res.body);
          final rawText = data['tafsir']?['text'] as String? ?? '';
          final cleanText = _cleanTafsirHtml(rawText);
          if (cleanText.isNotEmpty) {
            _setTafsirCache(cacheKey, cleanText);
            await db.saveExtraTafsir(
              editionId,
              surahNumber,
              ayahNumber,
              cleanText,
            );
            return cleanText;
          }
        }
      }
    } catch (_) {}

    final fallbackMsg = isEnglishEdition
        ? 'Tafsir for this verse is unavailable offline. Connect to the internet once to load it.'
        : 'التفسير غير متوفر لهذه الآية دون إنترنت. يرجى الاتصال بالإنترنت لتحميله.';
    return fallbackMsg;
  }

  // ─── Reverse Geocoding ───────────────────────────────────────────────────
  static Future<Map<String, String>> reverseGeocode(
    double latitude,
    double longitude,
  ) async {
    // If building for F-Droid flavor (or default), use Photon directly for 100% open-source geocoding
    if (appFlavor == 'fdroid') {
      final photonResult = await _reverseGeocodePhoton(latitude, longitude);
      if (photonResult != null) return photonResult;
    }

    // Otherwise (or if Play flavor), try Google Geocoding first with Photon fallback
    try {
      List<Placemark> placemarks = await placemarkFromCoordinates(
        latitude,
        longitude,
      );
      if (placemarks.isNotEmpty) {
        final place = placemarks.first;

        List<String> parts = [];

        if (place.street != null && place.street!.isNotEmpty) {
          parts.add(place.street!);
        } else if (place.thoroughfare != null &&
            place.thoroughfare!.isNotEmpty) {
          parts.add(place.thoroughfare!);
        } else if (place.name != null &&
            place.name!.isNotEmpty &&
            !place.name!.contains('+')) {
          parts.add(place.name!);
        }

        if (place.subLocality != null && place.subLocality!.isNotEmpty) {
          parts.add(place.subLocality!);
        }

        if (place.locality != null && place.locality!.isNotEmpty) {
          parts.add(place.locality!);
        } else if (place.subAdministrativeArea != null &&
            place.subAdministrativeArea!.isNotEmpty) {
          parts.add(place.subAdministrativeArea!);
        } else if (place.administrativeArea != null &&
            place.administrativeArea!.isNotEmpty) {
          parts.add(place.administrativeArea!);
        }

        List<String> uniqueParts = [];
        for (var p in parts) {
          bool isSubset = uniqueParts.any(
            (u) => u.contains(p) || p.contains(u),
          );
          if (!uniqueParts.contains(p) && (!isSubset || uniqueParts.isEmpty)) {
            uniqueParts.add(p);
          } else if (isSubset) {
            // Prefer the longer, more descriptive one if they are subsets
            int idx = uniqueParts.indexWhere(
              (u) => u.contains(p) || p.contains(u),
            );
            if (idx != -1 && p.length > uniqueParts[idx].length) {
              uniqueParts[idx] = p;
            }
          }
        }

        String exactLocation = uniqueParts.take(2).join(', ');
        if (exactLocation.isEmpty) exactLocation = 'Unknown Location';

        final country = place.country ?? 'Unknown Country';
        return {'city': exactLocation, 'country': country};
      }
    } catch (_) {
      // Fallback to Photon if Google geocoding fails (e.g. de-googled ROMs / missing backend)
      final fallback = await _reverseGeocodePhoton(latitude, longitude);
      if (fallback != null) return fallback;
    }
    return {'city': 'My Location', 'country': 'GPS'};
  }

  /// Open-source reverse geocoding via Photon (Komoot / OpenStreetMap).
  /// Fast, keyless, and 100% Google Play Services free for F-Droid.
  static Future<Map<String, String>?> _reverseGeocodePhoton(
    double latitude,
    double longitude,
  ) async {
    try {
      final langParam = TranslationService.isArabic ? 'default' : 'en';
      final uri = Uri.parse(
        'https://photon.komoot.io/reverse?lat=$latitude&lon=$longitude&lang=$langParam',
      );
      final response = await http
          .get(
            uri,
            headers: {
              'User-Agent':
                  'AyaIslamicApp/1.0 (https://github.com/Cancellls/Aya)',
            },
          )
          .timeout(const Duration(seconds: 5));

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body) as Map<String, dynamic>;
        final features = data['features'] as List?;
        if (features != null && features.isNotEmpty) {
          final props = features.first['properties'] as Map<String, dynamic>?;
          if (props != null) {
            final street = (props['street'] as String?)?.trim();
            final name = (props['name'] as String?)?.trim();
            final district =
                (props['district'] as String?)?.trim() ??
                (props['locality'] as String?)?.trim();
            final city =
                (props['city'] as String?)?.trim() ??
                (props['town'] as String?)?.trim() ??
                (props['village'] as String?)?.trim() ??
                (props['state'] as String?)?.trim();
            final country = (props['country'] as String?)?.trim() ?? '';

            List<String> parts = [];
            if (street != null && street.isNotEmpty) {
              parts.add(street);
            } else if (name != null && name.isNotEmpty && name != city) {
              parts.add(name);
            }

            if (district != null && district.isNotEmpty && district != city) {
              parts.add(district);
            }

            if (city != null && city.isNotEmpty) {
              parts.add(city);
            }

            String displayLocation = parts.take(2).join(', ');
            if (displayLocation.isEmpty) {
              displayLocation = name ?? city ?? 'Unknown Location';
            }

            return {
              'city': displayLocation,
              'country': country.isNotEmpty ? country : 'GPS',
            };
          }
        }
      }
    } catch (e) {
      debugPrint('Photon reverse geocoding error: $e');
    }
    return null;
  }

  static Future<Position?> getBestLocation() async {
    try {
      final position = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          timeLimit: Duration(seconds: 7),
        ),
      );
      return position;
    } catch (e) {
      // ignore: avoid_print
      print('getCurrentPosition failed: $e. Trying last known position...');
    }

    try {
      final lastKnown = await Geolocator.getLastKnownPosition();
      if (lastKnown != null) return lastKnown;
    } catch (e) {
      // ignore: avoid_print
      print('getLastKnownPosition failed: $e');
    }

    return null;
  }

  // ─── Audio URLs ────────────────────────────────────────────────────────
  static const Map<String, String> _everyAyahFolders = {
    'ar.saadalghamidi': 'Ghamadi_40kbps',
    'ar.ibrahimakhbar': 'Ibrahim_Akhdar_32kbps',
    'ar.muhammadjibreel': 'Muhammad_Jibreel_128kbps',
    'ar.alqasim': 'Muhsin_Al_Qasim_192kbps',
    'ar.husarymuallim': 'Husary_Muallim_128kbps',
    'ar.abdulbasitmujawwad': 'Abdul_Basit_Mujawwad_128kbps',
    'ar.minshawimujawwad': 'Minshawy_Mujawwad_192kbps',
    'warsh.dosary': 'warsh/warsh_ibrahim_aldosary_128kbps',
    'warsh.yassin': 'warsh/warsh_yassin_al_jazaery_64kbps',
  };

  static const Map<String, String> _islamicNetworkAlias = {
    'ar.sudais': 'ar.abdurrahmaansudais',
    'ar.abdulbasitmurattal': 'ar.abdulsamad',
    'ar.shatri': 'ar.shaatree',
    'ar.rifai': 'ar.hanirifai',
  };

  /// Reciters hosted only at 64 kbps on cdn.islamic.network (128 returns 403).
  static const Set<String> _islamicNetwork64 = {
    'ar.abdurrahmaansudais',
    'ar.abdulsamad',
    'ar.hanirifai',
    'ar.saoodshuraym',
    'ar.aymanswoaid',
    'ar.abdulbasitmurattal',
  };

  static String buildAyahAudioUrl(
    int globalAyahNumber,
    int surahNumber,
    int ayahNumberInSurah, {
    String reciter = 'ar.alafasy',
    String quranScriptType = 'hafs',
  }) {
    if (reciter.startsWith('mp3quran_server_')) {
      return '';
    }
    final everyAyahFolder = _everyAyahFolders[reciter];
    if (everyAyahFolder != null) {
      final s3 = surahNumber.toString().padLeft(3, '0');
      final a3 = ayahNumberInSurah.toString().padLeft(3, '0');
      return 'https://everyayah.com/data/$everyAyahFolder/$s3$a3.mp3';
    }
    final networkId = _islamicNetworkAlias[reciter] ?? reciter;
    final bitrate = _islamicNetwork64.contains(reciter) ||
            _islamicNetwork64.contains(networkId)
        ? 64
        : 128;
    return 'https://cdn.islamic.network/quran/audio/$bitrate/$networkId/$globalAyahNumber.mp3';
  }

  /// Authoritative full-surah MP3 templates (`{n}` = surah number, `{nnn}` = 3-digit padded).
  static const Map<String, String> _surahAudioTemplates = {
    'ar.alafasy': 'https://download.quranicaudio.com/qdc/mishari_al_afasy/murattal/{n}.mp3',
    'ar.abdurrahmaansudais': 'https://download.quranicaudio.com/qdc/abdurrahmaan_as_sudais/murattal/{n}.mp3',
    'ar.sudais': 'https://download.quranicaudio.com/qdc/abdurrahmaan_as_sudais/murattal/{n}.mp3',
    'ar.mahermuaiqly': 'https://server12.mp3quran.net/maher/{nnn}.mp3',
    'ar.saadalghamidi': 'https://server7.mp3quran.net/s_gmd/{nnn}.mp3',
    'ar.abdullahbasfar': 'https://download.quranicaudio.com/quran/abdullaah_basfar/{nnn}.mp3',
    'ar.abdulsamad': 'https://download.quranicaudio.com/qdc/abdul_baset/murattal/{n}.mp3',
    'ar.abdulbasitmurattal': 'https://download.quranicaudio.com/qdc/abdul_baset/murattal/{n}.mp3',
    'ar.abdulbasitmujawwad': 'https://download.quranicaudio.com/qdc/abdul_baset/mujawwad/{n}.mp3',
    'ar.shaatree': 'https://download.quranicaudio.com/qdc/abu_bakr_shatri/murattal/{n}.mp3',
    'ar.shatri': 'https://download.quranicaudio.com/qdc/abu_bakr_shatri/murattal/{n}.mp3',
    'ar.ahmedajamy': 'https://server10.mp3quran.net/ajm/{nnn}.mp3',
    'ar.hanirifai': 'https://download.quranicaudio.com/qdc/hani_ar_rifai/murattal/{n}.mp3',
    'ar.rifai': 'https://download.quranicaudio.com/qdc/hani_ar_rifai/murattal/{n}.mp3',
    'ar.husary': 'https://download.quranicaudio.com/qdc/khalil_al_husary/murattal/{n}.mp3',
    'ar.husarymuallim': 'https://download.quranicaudio.com/qdc/khalil_al_husary/muallim/{n}.mp3',
    'ar.husarymujawwad': 'https://download.quranicaudio.com/quran/mahmood_khaleel_al-husaree_iza3a/{nnn}.mp3',
    'ar.hudhaify': 'https://download.quranicaudio.com/quran/huthayfi/{nnn}.mp3',
    'ar.ibrahimakhbar': 'https://download.quranicaudio.com/quran/ibrahim_al_akhdar/{nnn}.mp3',
    'ar.muhammadayyoub': 'https://download.quranicaudio.com/quran/muhammad_ayyoob/{nnn}.mp3',
    'ar.ayyoub': 'https://download.quranicaudio.com/quran/muhammad_ayyoob/{nnn}.mp3',
    'ar.muhammadjibreel': 'https://download.quranicaudio.com/quran/muhammad_jibreel/complete/{nnn}.mp3',
    'ar.minshawi': 'https://download.quranicaudio.com/qdc/siddiq_minshawi/murattal/{n}.mp3',
    'ar.minshawimujawwad': 'https://download.quranicaudio.com/quran/minshawi_mujawwad/{nnn}.mp3',
    'ar.saoodshuraym': 'https://download.quranicaudio.com/qdc/saud_ash-shuraym/murattal/{n}.mp3',
    'ar.alqasim': 'https://download.quranicaudio.com/quran/abdul_muhsin_alqasim/{nnn}.mp3',
    'ar.aymanswoaid': 'https://server15.mp3quran.net/a-rushdi/Almusshaf-Al-Mo-lim/{nnn}.mp3',
  };

  static String buildSurahAudioUrl(
    int surahNumber, {
    String reciter = 'ar.alafasy',
  }) {
    if (reciter.startsWith('mp3quran_server_')) {
      final server = reciter.substring(16);
      final formattedNumber = surahNumber.toString().padLeft(3, '0');
      return server.endsWith('/')
          ? '$server$formattedNumber.mp3'
          : '$server/$formattedNumber.mp3';
    }
    final pad3 = surahNumber.toString().padLeft(3, '0');
    final template = _surahAudioTemplates[reciter];
    if (template != null) {
      return template
          .replaceAll('{nnn}', pad3)
          .replaceAll('{n}', surahNumber.toString());
    }
    return 'https://cdn.islamic.network/quran/audio-surah/128/$reciter/$surahNumber.mp3';
  }
}
