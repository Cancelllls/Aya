import 'dart:convert';
import 'dart:io';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import '../services/storage_service.dart';
import '../services/database_service.dart';

/// Backup & restore bookmarks, settings, azkar, and prayer tracker data.
class BackupService {
  static const _excludedSettingsKeys = {
    'hadith_bookmarks',
    'quran_bookmarks',
    'my_azkar_json',
    'custom_dhikrs',
  };

  static bool _isTransientPrefKey(String key) {
    return _excludedSettingsKeys.contains(key) ||
        key.startsWith('widget_') ||
        key.startsWith('cache_') ||
        key.startsWith('sharh_') ||
        key.startsWith('last_fetch_') ||
        key.startsWith('translation_cache_');
  }

  static Future<Map<String, dynamic>> exportData() async {
    final storage = await StorageService.getInstance();
    final db = await DatabaseService.getInstance();
    final prefs = StorageService.prefs;

    final bookmarks = storage.getStringList('hadith_bookmarks') ?? [];
    final quranBookmarks = storage.getStringList('quran_bookmarks') ?? [];
    final sqliteBookmarks = await db.getBookmarks();
    final sqliteCustomDhikrs = await db.getCustomDhikrs();
    final myAzkarJson = storage.getString('my_azkar_json');

    // Collect only explicitly stored settings with exact runtime types.
    final settings = <String, dynamic>{};
    for (final key in prefs.getKeys()) {
      if (_isTransientPrefKey(key)) continue;
      final val = prefs.get(key);
      if (val is String || val is bool || val is int || val is double || val is List<String>) {
        settings[key] = val;
      }
    }

    final rawLegacyAzkar = prefs.get('custom_dhikrs');
    final azkar = rawLegacyAzkar is List
        ? rawLegacyAzkar.map((e) => e.toString()).toList()
        : (rawLegacyAzkar is String && rawLegacyAzkar.isNotEmpty
              ? [rawLegacyAzkar]
              : <String>[]);

    // Prayer tracker — preserve string 'date' column while converting statuses to int.
    final rawTracker = await db.getPrayerTrackerRange(
      '2020-01-01',
      '2035-01-01',
    );
    final tracker = rawTracker.map((row) {
      return row.map((k, v) {
        if (k == 'date') return MapEntry(k, v?.toString() ?? '');
        return MapEntry(k, v is int ? v : int.tryParse(v.toString()) ?? 0);
      });
    }).toList();

    return {
      'version': 2,
      'exported_at': DateTime.now().toIso8601String(),
      'bookmarks': bookmarks,
      'quran_bookmarks': quranBookmarks,
      'sqlite_bookmarks': sqliteBookmarks,
      'sqlite_custom_dhikrs': sqliteCustomDhikrs,
      if (myAzkarJson.isNotEmpty) 'my_azkar_json': myAzkarJson,
      'settings': settings,
      'custom_azkar': azkar,
      'prayer_tracker': tracker,
    };
  }

  static Future<int> importData(Map<String, dynamic> data) async {
    final storage = await StorageService.getInstance();
    final db = await DatabaseService.getInstance();
    int imported = 0;

    final bookmarks = (data['bookmarks'] as List?)?.map((e) => e.toString()).toList() ?? [];
    if (bookmarks.isNotEmpty) {
      await storage.setStringList('hadith_bookmarks', bookmarks);
      imported++;
    }

    final qbm = (data['quran_bookmarks'] as List?)?.map((e) => e.toString()).toList() ?? [];
    if (qbm.isNotEmpty) {
      await storage.setStringList('quran_bookmarks', qbm);
      imported++;
    }

    final sqliteBookmarks = data['sqlite_bookmarks'] as List? ?? [];
    for (final row in sqliteBookmarks) {
      if (row is! Map) continue;
      final surahNum = row['surah_number'] is int
          ? row['surah_number'] as int
          : int.tryParse(row['surah_number']?.toString() ?? '') ?? 0;
      final ayahNum = row['ayah_number'] is int
          ? row['ayah_number'] as int
          : int.tryParse(row['ayah_number']?.toString() ?? '') ?? 1;
      final surahName = (row['surah_name'] ?? '').toString();
      if (surahNum > 0) {
        await db.addBookmark(surahNum, surahName, ayahNum);
      }
    }
    if (sqliteBookmarks.isNotEmpty) imported++;

    final myAzkarJson = data['my_azkar_json']?.toString() ?? '';
    if (myAzkarJson.isNotEmpty) {
      await storage.setString('my_azkar_json', myAzkarJson);
      imported++;
    }

    final sqliteCustomDhikrs = data['sqlite_custom_dhikrs'] as List? ?? [];
    for (final row in sqliteCustomDhikrs) {
      if (row is! Map) continue;
      final id = (row['id'] ?? '').toString();
      final name = (row['name'] ?? '').toString();
      if (id.isEmpty || name.isEmpty) continue;
      final count = row['current_count'] is int
          ? row['current_count'] as int
          : int.tryParse(row['current_count']?.toString() ?? '') ?? 0;
      await db.addCustomDhikr(
        id: id,
        name: name,
        arabic: (row['arabic'] ?? '').toString(),
        translation: (row['translation'] ?? '').toString(),
        target: row['target'] is int
            ? row['target'] as int
            : int.tryParse(row['target']?.toString() ?? '') ?? 33,
        currentCount: count,
      );
    }
    if (sqliteCustomDhikrs.isNotEmpty) imported++;

    final settings = data['settings'] as Map<String, dynamic>? ?? {};
    for (var e in settings.entries) {
      if (e.value is String) {
        await storage.setString(e.key, e.value as String);
      } else if (e.value is bool) {
        await storage.setBool(e.key, e.value as bool);
      } else if (e.value is List) {
        await storage.setStringList(
          e.key,
          (e.value as List).map((v) => v.toString()).toList(),
        );
      } else if (e.value is num) {
        if (e.key == 'custom_fajr_angle' ||
            e.key == 'custom_isha_angle' ||
            e.key == 'latitude' ||
            e.key == 'longitude' ||
            e.key == 'quran_font_size' ||
            e.value is double) {
          await storage.setDouble(e.key, (e.value as num).toDouble());
        } else {
          await storage.setInt(e.key, (e.value as num).toInt());
        }
      }
    }
    if (settings.isNotEmpty) imported++;

    final azkar = (data['custom_azkar'] as List?)?.map((e) => e.toString()).toList() ?? [];
    if (azkar.isNotEmpty) {
      await storage.setStringList('custom_dhikrs', azkar);
      imported++;
    }

    final tracker = data['prayer_tracker'] as List? ?? [];
    for (var item in tracker) {
      if (item is! Map) continue;
      final date = (item['date'] ?? '').toString();
      if (date.isEmpty || date == '0') continue;
      for (var prayer in ['fajr', 'dhuhr', 'asr', 'maghrib', 'isha']) {
        final v = item[prayer];
        if (v == null) continue;
        final status = v is int ? v : int.tryParse(v.toString()) ?? 0;
        if (status >= 0) await db.updatePrayerTracker(date, prayer, status);
      }
    }
    if (tracker.isNotEmpty) imported++;
    return imported;
  }

  static Future<String> exportToFile() async {
    final data = await exportData();
    final dir = await getApplicationDocumentsDirectory();
    final file = File('${dir.path}/aya_backup.json');
    await file.writeAsString(const JsonEncoder.withIndent('  ').convert(data));
    return file.path;
  }

  static Future<void> shareBackup() async {
    final path = await exportToFile();
    final file = XFile(path, mimeType: 'application/json');
    await SharePlus.instance.share(
      ShareParams(files: [file], text: 'Aya Backup'),
    );
  }

  /// Read backup from a user-specified file path.
  /// On Android, users can export to Downloads and reference it there.
  static Future<String?> readBackupFromPath(String path) async {
    try {
      final file = File(path);
      if (!await file.exists()) return null;
      return await file.readAsString();
    } catch (_) {
      return null;
    }
  }
}
