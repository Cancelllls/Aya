import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:aya_app/services/backup_service.dart';
import 'package:aya_app/services/database_service.dart';
import 'package:aya_app/services/storage_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Backup Schema Validation & Roundtrip', () {
    test('validates backup JSON structure with all expected keys', () {
      final sampleBackup = {
        'version': 1,
        'exported_at': '2026-08-19T12:00:00.000Z',
        'bookmarks': ['hadith_bukhari_1'],
        'quran_bookmarks': ['{"surah":1,"ayah":1}'],
        'settings': {
          'prayer_method': 'Egyptian',
          'theme_preset': 'teal_gold',
          'lang_code': 'ar',
          'calc_method': 5,
        },
        'custom_azkar': [],
        'prayer_tracker': [
          {'date': '2026-08-19', 'fajr': 1, 'dhuhr': 1, 'asr': 1, 'maghrib': 1, 'isha': 1}
        ],
      };

      final jsonStr = jsonEncode(sampleBackup);
      final decoded = jsonDecode(jsonStr) as Map<String, dynamic>;

      expect(decoded['version'], equals(1));
      expect(decoded.containsKey('exported_at'), isTrue);
      expect(decoded.containsKey('bookmarks'), isTrue);
      expect(decoded.containsKey('quran_bookmarks'), isTrue);
      expect(decoded.containsKey('settings'), isTrue);
      expect(decoded.containsKey('custom_azkar'), isTrue);
      expect(decoded.containsKey('prayer_tracker'), isTrue);

      final settings = decoded['settings'] as Map<String, dynamic>;
      expect(settings['prayer_method'], equals('Egyptian'));
      expect(settings['calc_method'], equals(5));
    });

    test('exportData and importData preserve prayer_tracker date strings, SQLite bookmarks, custom dhikrs, and unset defaults', () async {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
      final tempDir = await Directory.systemTemp.createTemp('aya_backup_test_');
      addTearDown(() async {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });
      await databaseFactoryFfi.setDatabasesPath(tempDir.path);
      SharedPreferences.setMockInitialValues({});

      final storage = await StorageService.getInstance();
      final db = await DatabaseService.getInstance();

      await storage.setInt('calc_method', 5);
      await storage.setDouble('latitude', 30.0444);
      await storage.setString('my_azkar_json', '[{"id":"custom_1","arabic":"سبحان الله"}]');
      await db.addBookmark(2, 'سورة البقرة', 255);
      await db.addCustomDhikr(
        id: 'dhikr_1',
        name: 'Istighfar',
        arabic: 'أستغفر الله',
        translation: 'I seek forgiveness from Allah',
        target: 100,
        currentCount: 42,
      );
      await db.updatePrayerTracker('2026-08-19', 'fajr', 1);
      await db.updatePrayerTracker('2026-08-19', 'isha', 2);

      final exported = await BackupService.exportData();

      // Verify tracker date string preserved (never turned into 0)
      final tracker = (exported['prayer_tracker'] as List).cast<Map<String, dynamic>>();
      expect(tracker.any((r) => r['date'] == '2026-08-19' && r['fajr'] == 1 && r['isha'] == 2), isTrue);

      // Verify unset bool defaults (like morning_azkar_reminder) are NOT forced to false
      final exportedSettings = exported['settings'] as Map<String, dynamic>;
      expect(exportedSettings['calc_method'], 5);
      expect(exportedSettings.containsKey('morning_azkar_reminder'), isFalse);
      expect(exported['my_azkar_json'], '[{"id":"custom_1","arabic":"سبحان الله"}]');

      // Wipe and restore via importData
      await storage.clearAll();
      await db.removeBookmark(2, ayah: 255);
      await db.updatePrayerTracker('2026-08-19', 'fajr', 0);
      await db.updatePrayerTracker('2026-08-19', 'isha', 0);

      final importedSections = await BackupService.importData(
        jsonDecode(jsonEncode(exported)) as Map<String, dynamic>,
      );
      expect(importedSections, greaterThanOrEqualTo(4));

      final restoredBookmarks = await db.getBookmarks();
      expect(restoredBookmarks.any((b) => b['surah_number'] == 2 && b['ayah_number'] == 255), isTrue);

      final restoredTracker = await db.getPrayerTrackerRange('2026-08-19', '2026-08-19');
      expect(restoredTracker.first['date'], '2026-08-19');
      expect(restoredTracker.first['fajr'], 1);
      expect(restoredTracker.first['isha'], 2);

      final restoredDhikrs = await db.getCustomDhikrs();
      expect(restoredDhikrs.any((d) => d['id'] == 'dhikr_1' && d['current_count'] == 42), isTrue);
      expect(storage.getString('my_azkar_json'), '[{"id":"custom_1","arabic":"سبحان الله"}]');
      expect(storage.getBool('morning_azkar_reminder', defaultValue: true), isTrue);
    });
  });
}
