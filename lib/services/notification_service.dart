import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/services.dart';
import 'package:flutter/material.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:hijri/hijri_calendar.dart';
import 'package:timezone/data/latest_all.dart' as tz;
import 'package:timezone/timezone.dart' as tz;
import 'package:intl/intl.dart';
import '../models/prayer_models.dart';
import 'storage_service.dart';
import 'offline_prayer_service.dart';
import 'translation_service.dart';
import 'quran_verses.dart';
import 'adhan_audio_service.dart';
import 'database_service.dart';
import '../core/adhan_native_controller.dart';

@pragma('vm:entry-point')
void notificationTapBackground(
  NotificationResponse notificationResponse,
) async {
  WidgetsFlutterBinding.ensureInitialized();
  if (notificationResponse.actionId == 'action_prayed' ||
      notificationResponse.actionId == 'action_missed') {
    final payload = notificationResponse.payload;
    if (payload != null && payload.startsWith('tracker:')) {
      final parts = payload.split(':');
      if (parts.length >= 3) {
        try {
          final dateStr = parts[1];
          final prayerKey = parts[2];
          final db = await DatabaseService.getInstance();
          await db.updatePrayerTracker(
            dateStr,
            prayerKey,
            notificationResponse.actionId == 'action_prayed' ? 1 : 0,
          );
        } catch (e) {
          // Ignore
        }
      }
    }
    // Force cancel the notification
    if (notificationResponse.id != null) {
      final plugin = FlutterLocalNotificationsPlugin();
      await plugin.cancel(id: notificationResponse.id!);
    }
  } else if (notificationResponse.actionId == 'action_stop_adhan') {
    try {
      const MethodChannel('com.quran.aya/system').invokeMethod('stopAdhan');
    } catch (_) {}
  }
}

class NotificationService {
  static final NotificationService _instance = NotificationService._internal();
  factory NotificationService() => _instance;
  NotificationService._internal();

  bool _isScheduling = false;
  bool _pendingReschedule = false;
  PrayerTimeData? _pendingPrayerData;
  StorageService? _pendingStorage;

  /// Parse a prayer time string (24h "18:15", "18:15 (EET)", 12h "6:15 PM",
  /// or localized Arabic "06:15 م" / "05:10 ص") into a 24-hour (hour, minute) pair.
  static (int hour, int minute)? parseTimeToHourMinute(String rawTime) {
    final trimmed = rawTime.trim();
    if (trimmed.isEmpty || trimmed == '--:--') return null;

    // Normalize Eastern Arabic-Indic digits if present.
    const eastern = '٠١٢٣٤٥٦٧٨٩';
    final buf = StringBuffer();
    for (int i = 0; i < trimmed.length; i++) {
      final idx = eastern.indexOf(trimmed[i]);
      buf.write(idx >= 0 ? idx.toString() : trimmed[i]);
    }
    final normalized = buf.toString();
    final lower = normalized.toLowerCase();
    final isPm = lower.contains('pm') || normalized.contains('م');
    final isAm = lower.contains('am') || normalized.contains('ص');

    final match = RegExp(r'(\d{1,2}):(\d{1,2})').firstMatch(normalized);
    if (match == null) return null;
    int? h = int.tryParse(match.group(1)!);
    final m = int.tryParse(match.group(2)!);
    if (h == null || m == null || h < 0 || h > 23 || m < 0 || m > 59) {
      return null;
    }
    if (isPm && h < 12) {
      h += 12;
    } else if (isAm && h == 12) {
      h = 0;
    }
    return (h, m);
  }

  DateTime _parsePrayerToday(DateTime dt, String timeStr) {
    final hm = parseTimeToHourMinute(timeStr);
    if (hm == null) return DateTime(dt.year, dt.month, dt.day);
    return DateTime(dt.year, dt.month, dt.day, hm.$1, hm.$2);
  }

  String _timeForPrayer(PrayerTimeData data, String prayerName) {
    switch (prayerName.toLowerCase()) {
      case 'fajr':
        return data.fajr;
      case 'dhuhr':
        return data.dhuhr;
      case 'asr':
        return data.asr;
      case 'maghrib':
        return data.maghrib;
      case 'isha':
        return data.isha;
      default:
        return '';
    }
  }

  static const List<int> islamicVibrationPattern = [
    0,
    300,
    150,
    300,
    150,
    200,
    150,
    300,
    150,
    300,
    150,
    200,
    150,
    300,
    150,
    300,
    150,
    200,
  ];

  static const List<int> islamicVibrationAmplitudes = [
    0,
    200,
    0,
    200,
    0,
    100,
    0,
    200,
    0,
    200,
    0,
    100,
    0,
    200,
    0,
    200,
    0,
    100,
  ];

  static void stopActiveAdhan() {
    try {
      const MethodChannel('com.quran.aya/system').invokeMethod('stopAdhan');
    } catch (_) {}
  }

  Future<void> scheduleHijriEventReminder({
    required int id,
    required String title,
    required String body,
    required DateTime scheduledDate,
  }) async {
    if (scheduledDate.isBefore(DateTime.now())) return;

    const androidDetails = AndroidNotificationDetails(
      'hijri_reminders',
      'Hijri Event Reminders',
      channelDescription: 'Reminders for special Islamic Hijri events',
      importance: Importance.high,
      priority: Priority.high,
    );
    const notificationDetails = NotificationDetails(android: androidDetails);

    final tzDateTime = tz.TZDateTime.from(scheduledDate, tz.local);
    try {
      await _notificationsPlugin.zonedSchedule(
        id: id,
        title: title,
        body: body,
        scheduledDate: tzDateTime,
        notificationDetails: notificationDetails,
        androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
        payload: 'prayer_times',
      );
    } catch (_) {
      await _notificationsPlugin.zonedSchedule(
        id: id,
        title: title,
        body: body,
        scheduledDate: tzDateTime,
        notificationDetails: notificationDetails,
        androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
        payload: 'prayer_times',
      );
    }
  }

  static bool isNotificationArabic(StorageService storage) {
    final notifLang = storage.getString(
      'notification_lang',
      defaultValue: 'follow_app',
    );
    return resolveIsArabic(notifLang);
  }

  static bool resolveIsArabic(String notifLang) {
    if (notifLang == 'ar') return true;
    if (notifLang == 'en') return false;
    return TranslationService.isArabic;
  }

  static bool timezoneFallbackToUtc = false;
  static final StreamController<String?> selectNotificationStream =
      StreamController<String?>.broadcast();

  final FlutterLocalNotificationsPlugin _notificationsPlugin =
      FlutterLocalNotificationsPlugin();

  Future<void> init() async {
    tz.initializeTimeZones();
    try {
      // ponytail: YAGNI external dependency for this simple string check
      final String timeZoneName =
          await const MethodChannel(
            'com.quran.aya/system',
          ).invokeMethod<String>('getTimeZoneName') ??
          'UTC';
      tz.setLocalLocation(tz.getLocation(timeZoneName));
    } catch (_) {
      timezoneFallbackToUtc = true;
      tz.setLocalLocation(tz.getLocation('UTC'));
    }

    // Pre-create all notification channels so they exist before any use
    final androidPlugin = _notificationsPlugin
        .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin
        >();
    if (androidPlugin != null) {
      // Adhan channel is created natively in AdhanBroadcastReceiver (v4).
      await androidPlugin.createNotificationChannel(
        const AndroidNotificationChannel(
          'pre_adhan_native_v4',
          'Pre-Adhan Alerts',
          description: 'Reminders before prayer time',
          importance: Importance.max,
          enableVibration: true,
          audioAttributesUsage: AudioAttributesUsage.alarm,
        ),
      );
      await androidPlugin.createNotificationChannel(
        const AndroidNotificationChannel(
          'pre_adhan_tone_chime_v2',
          'Pre-Adhan Chime Alerts',
          description: 'Gentle chime reminders before prayer time',
          importance: Importance.max,
          enableVibration: true,
          audioAttributesUsage: AudioAttributesUsage.alarm,
          sound: RawResourceAndroidNotificationSound('prayer_reminder_call'),
        ),
      );
      await androidPlugin.createNotificationChannel(
        const AndroidNotificationChannel(
          'pre_adhan_tone_call_v1',
          'Pre-Adhan Voice Alerts',
          description: 'Voice call reminders before prayer time',
          importance: Importance.max,
          enableVibration: true,
          audioAttributesUsage: AudioAttributesUsage.alarm,
          sound: RawResourceAndroidNotificationSound('prayer_reminder_call'),
        ),
      );
      await androidPlugin.createNotificationChannel(
        const AndroidNotificationChannel(
          'pre_adhan_tone_takbeer_v1',
          'Pre-Adhan Takbeer Alerts',
          description: 'Takbeer alerts before prayer time',
          importance: Importance.max,
          enableVibration: true,
          audioAttributesUsage: AudioAttributesUsage.alarm,
          sound: RawResourceAndroidNotificationSound(
            'adhan_meshary_al_fasy_kuwait',
          ),
        ),
      );
      await androidPlugin.createNotificationChannel(
        const AndroidNotificationChannel(
          'pre_adhan_tone_salati_v1',
          'Pre-Adhan Ela Salati Alerts',
          description: 'Ela Salati reminders before prayer time',
          importance: Importance.max,
          enableVibration: true,
          audioAttributesUsage: AudioAttributesUsage.alarm,
          sound: RawResourceAndroidNotificationSound('pre_adhan_ela_salati'),
        ),
      );
      await androidPlugin.createNotificationChannel(
        const AndroidNotificationChannel(
          'pre_adhan_system_channel_v1',
          'Pre-Adhan System Sound Alerts',
          description: 'Standard system tone reminders before prayer time',
          importance: Importance.max,
          enableVibration: true,
          audioAttributesUsage: AudioAttributesUsage.alarm,
        ),
      );
      // Exact alarm permission warning channel
      await androidPlugin.createNotificationChannel(
        const AndroidNotificationChannel(
          'exact_alarm_warning',
          'Permission Required',
          description: 'Alerts when exact alarm permission is missing',
          importance: Importance.high,
        ),
      );
    }

    const AndroidInitializationSettings initializationSettingsAndroid =
        AndroidInitializationSettings('ic_notification');

    const DarwinInitializationSettings initializationSettingsDarwin =
        DarwinInitializationSettings(
          requestAlertPermission: false,
          requestBadgePermission: false,
          requestSoundPermission: false,
        );

    const InitializationSettings initializationSettings =
        InitializationSettings(
          android: initializationSettingsAndroid,
          iOS: initializationSettingsDarwin,
        );

    await _notificationsPlugin.initialize(
      settings: initializationSettings,
      onDidReceiveNotificationResponse: (NotificationResponse response) async {
        if (response.actionId == 'action_stop_adhan') {
          stopActiveAdhan();
          return;
        }
        if (response.actionId == 'action_prayed' ||
            response.actionId == 'action_missed') {
          final payload = response.payload;
          if (payload != null && payload.startsWith('tracker:')) {
            final parts = payload.split(':');
            if (parts.length >= 3) {
              try {
                final dateStr = parts[1];
                final prayerKey = parts[2];
                final db = await DatabaseService.getInstance();
                await db.updatePrayerTracker(
                  dateStr,
                  prayerKey,
                  response.actionId == 'action_prayed' ? 1 : 0,
                );
              } catch (e) {
                // Ignore
              }
            }
          }
          if (response.id != null) {
            await _notificationsPlugin.cancel(id: response.id!);
          }
        }
        selectNotificationStream.add(response.payload);
      },
      onDidReceiveBackgroundNotificationResponse: notificationTapBackground,
    );

    try {
      final storage = await StorageService.getInstance();
      await scheduleDailyReminders(storage);
    } catch (_) {}
  }

  Future<bool> checkPermissions() async {
    if (Platform.isAndroid) {
      try {
        final bool? enabled = await _notificationsPlugin
            .resolvePlatformSpecificImplementation<
              AndroidFlutterLocalNotificationsPlugin
            >()
            ?.areNotificationsEnabled();
        return enabled ?? false;
      } catch (_) {
        return false;
      }
    }
    return true;
  }

  Future<bool> requestPermissions() async {
    final androidImplementation = _notificationsPlugin
        .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin
        >();

    final bool? androidGranted = await androidImplementation
        ?.requestNotificationsPermission();
    await androidImplementation?.requestExactAlarmsPermission();

    final bool? iosGranted = await _notificationsPlugin
        .resolvePlatformSpecificImplementation<
          IOSFlutterLocalNotificationsPlugin
        >()
        ?.requestPermissions(alert: true, badge: true, sound: true);
    return (androidGranted ?? false) || (iosGranted ?? false);
  }

  /// Check whether the device can schedule exact alarms (Android 12+).
  /// Returns true if granted or on a platform where it isn't required.
  static Future<bool> canScheduleExactAlarms() async {
    if (!Platform.isAndroid) return true;
    try {
      const platform = MethodChannel('com.quran.aya/system');
      return await platform.invokeMethod<bool>('checkExactAlarmPermission') ??
          false;
    } catch (_) {
      return true; // Don't block scheduling on check failure
    }
  }

  /// Show a system notification telling the user to grant exact alarm
  /// permission (mirrors Five Prayers' CannotScheduleExactAlarmNotification).
  static Future<void> _warnMissingExactAlarmPermission() async {
    try {
      final plugin = FlutterLocalNotificationsPlugin();
      const androidDetails = AndroidNotificationDetails(
        'exact_alarm_warning',
        'Permission Required',
        channelDescription: 'Alerts when exact alarm permission is missing',
        importance: Importance.high,
      );
      const details = NotificationDetails(android: androidDetails);
      await plugin.zonedSchedule(
        id: 9901,
        title: TranslationService.isArabic
            ? 'مطلوب إذن المنبهات الدقيقة'
            : 'Exact Alarm Permission Required',
        body: TranslationService.isArabic
            ? 'بدون هذا الإذن، لن يتم تشغيل الأذان في موعده. امنحه من الإعدادات.'
            : 'Without this permission, Adhan will not play. Grant it in Settings.',
        scheduledDate: tz.TZDateTime.now(
          tz.local,
        ).add(const Duration(seconds: 2)),
        androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
        notificationDetails: details,
      );
    } catch (_) {}
  }

  Future<void> cancelAllNotifications() async {
    try {
      await _notificationsPlugin.cancelAll();
    } catch (_) {}
    try {
      await AdhanNativeController.instance.cancelAllAlarms();
    } catch (_) {}
  }

  Future<void> schedulePrayerAlarms(
    PrayerTimeData prayerData,
    StorageService storage,
  ) async {
    // Validate prayer data
    final isValid =
        prayerData.fajr.isNotEmpty &&
        prayerData.dhuhr.isNotEmpty &&
        prayerData.asr.isNotEmpty &&
        prayerData.maghrib.isNotEmpty &&
        prayerData.isha.isNotEmpty;
    if (!isValid) return;

    if (_isScheduling) {
      _pendingReschedule = true;
      _pendingPrayerData = prayerData;
      _pendingStorage = storage;
      return;
    }
    _isScheduling = true;

    try {
      // Guard: all prayer-critical notifications (adhan, pre-adhan, tracker,
      // ramadan, islamic events) use exact alarms. Skip everything and warn
      // once if the permission is missing (mirrors Five Prayers).
      final canSchedule = await canScheduleExactAlarms();
      if (!canSchedule) {
        await _warnMissingExactAlarmPermission();
        return;
      }

      // Cancel pending prayer notifications while preserving daily reminder IDs (3000..3010)
      try {
        final pending = await _notificationsPlugin.pendingNotificationRequests();
        await Future.wait(
          pending
              .where((r) => r.id < 3000 || r.id > 3010)
              .map((r) => _notificationsPlugin.cancel(id: r.id)),
        );
      } catch (_) {}
      try {
        await AdhanNativeController.instance.cancelAllAlarms();
      } catch (_) {}

      final alertFajr = storage.getBool('alert_fajr', defaultValue: true);
      final alertDhuhr = storage.getBool('alert_dhuhr', defaultValue: true);
      final alertAsr = storage.getBool('alert_asr', defaultValue: true);
      final alertMaghrib = storage.getBool('alert_maghrib', defaultValue: true);
      final alertIsha = storage.getBool('alert_isha', defaultValue: true);

      final prayersToSchedule = <String, String>{};
      if (alertFajr && prayerData.fajr.isNotEmpty) {
        prayersToSchedule['Fajr'] = prayerData.fajr;
      }
      if (alertDhuhr && prayerData.dhuhr.isNotEmpty) {
        prayersToSchedule['Dhuhr'] = prayerData.dhuhr;
      }
      if (alertAsr && prayerData.asr.isNotEmpty) {
        prayersToSchedule['Asr'] = prayerData.asr;
      }
      if (alertMaghrib && prayerData.maghrib.isNotEmpty) {
        prayersToSchedule['Maghrib'] = prayerData.maghrib;
      }
      if (alertIsha && prayerData.isha.isNotEmpty) {
        prayersToSchedule['Isha'] = prayerData.isha;
      }

      final now = DateTime.now();

      final soundTone = storage.getString(
        'notification_sound_tone',
        defaultValue: 'chime',
      );

      AndroidNotificationSound? getNotificationSound() {
        switch (soundTone) {
          case 'call':
            return const RawResourceAndroidNotificationSound(
              'prayer_reminder_call',
            );
          case 'takbeer':
            return const RawResourceAndroidNotificationSound(
              'adhan_meshary_al_fasy_kuwait',
            );
          case 'salati':
            return const RawResourceAndroidNotificationSound(
              'pre_adhan_ela_salati',
            );
          case 'system':
            return null;
          case 'chime':
          default:
            return const RawResourceAndroidNotificationSound(
              'prayer_reminder_call',
            );
        }
      }

      String getNotificationChannelId(bool isSound) {
        if (!isSound) return 'pre_adhan_native_v4';
        switch (soundTone) {
          case 'call':
            return 'pre_adhan_tone_call_v1';
          case 'takbeer':
            return 'pre_adhan_tone_takbeer_v1';
          case 'salati':
            return 'pre_adhan_tone_salati_v1';
          case 'system':
            return 'pre_adhan_system_channel_v1';
          case 'chime':
          default:
            return 'pre_adhan_tone_chime_v2';
        }
      }

      // Adhan notification details — sound played by Android OS via notification channel
      // This is exactly how FivePrayers does it: the notification itself carries the sound
      final globalAdhanMode = storage.getString(
        'adhan_alert_mode',
        defaultValue: 'real_reciter',
      );

      String getPrayerAdhanMode(String prayerName) {
        return storage.getString(
          'adhan_mode_${prayerName.toLowerCase()}',
          defaultValue: globalAdhanMode,
        );
      }

      String getAdhanSound(String prayerName) {
        final mode = getPrayerAdhanMode(prayerName);
        if (mode == 'silent' || mode == 'vibrate' || mode == 'off') return '';
        if (mode == 'beep') return 'prayer_reminder_call';
        final isFajr = prayerName == 'Fajr' || prayerName == 'fajr';
        final pLower = prayerName.toLowerCase();
        final customReciter = storage.getString(
          isFajr ? 'fajr_adhan_reciter' : 'adhan_reciter_$pLower',
          defaultValue: '',
        );
        final defaultReciter = storage.getString(
          'adhan_reciter',
          defaultValue: 'mishary',
        );
        final reciterKey = AdhanAudioService.resolveReciterId(
          isFajr: isFajr,
          customReciter: customReciter,
          defaultReciter: defaultReciter,
        );
        final filename = isFajr
            ? AdhanAudioService.fajrReciterUrls[reciterKey]
            : AdhanAudioService.standardReciterUrls[reciterKey];
        if (filename == null) {
          return isFajr
              ? 'adhan_fajr_meshary_al_fasy_kuwait'
              : 'adhan_meshary_al_fasy_kuwait';
        }
        return filename.replaceAll('.mp3', '');
      }

      final globalPreAdhanMins = storage.getInt(
        'pre_adhan_duration',
        defaultValue: 10,
      );
      final globalPreAdhanAlertMode = storage.getString(
        'pre_adhan_alert_mode',
        defaultValue: 'vibrate',
      );

      int getPrayerPreAdhanOffset(String prayerName) {
        switch (prayerName.toLowerCase()) {
          case 'fajr':
            return storage.getInt('pre_adhan_fajr_minutes', defaultValue: 20);
          case 'dhuhr':
            return storage.getInt('pre_adhan_dhuhr_minutes', defaultValue: 15);
          case 'asr':
            return storage.getInt('pre_adhan_asr_minutes', defaultValue: 15);
          case 'maghrib':
            return storage.getInt(
              'pre_adhan_maghrib_minutes',
              defaultValue: 10,
            );
          case 'isha':
            return storage.getInt('pre_adhan_isha_minutes', defaultValue: 15);
          default:
            return globalPreAdhanMins;
        }
      }

      String getPrayerPreAdhanMode(String prayerName) {
        final key = 'pre_adhan_${prayerName.toLowerCase()}_mode';
        return storage.getString(key, defaultValue: globalPreAdhanAlertMode);
      }

      final loc = storage.getLocation();
      final lat = (loc['latitude'] as num?)?.toDouble() ?? 30.0444;
      final lng = (loc['longitude'] as num?)?.toDouble() ?? 31.2357;
      final calcMethod = storage.getInt('calc_method', defaultValue: 0);
      final asrSchool = storage.getInt('asr_method', defaultValue: 0);
      final customFajr = storage.getDouble(
        'custom_fajr_angle',
        defaultValue: 18.0,
      );
      final customIsha = storage.getDouble(
        'custom_isha_angle',
        defaultValue: 17.0,
      );
      final List<PrayerTimeData> weekPrayerData = [];
      for (int i = 0; i <= 7; i++) {
        final dayDate = DateTime(now.year, now.month, now.day + i);
        try {
          weekPrayerData.add(
            await OfflinePrayerService.getPrayerTimes(
              latitude: lat,
              longitude: lng,
              method: calcMethod,
              school: asrSchool,
              date: dayDate,
              customFajr: customFajr,
              customIsha: customIsha,
            ),
          );
        } catch (_) {
          weekPrayerData.add(prayerData);
        }
      }

      int id = 1;

      for (final entry in prayersToSchedule.entries) {
        final name = entry.key;
        final isAr = isNotificationArabic(storage);
        final localizedName = isAr ? _arabicPrayerName(name) : name;

        final int preAdhanMins = getPrayerPreAdhanOffset(name);
        final String preAdhanAlertMode = getPrayerPreAdhanMode(name);
        final String prayerAdhanMode = getPrayerAdhanMode(name);

        for (int dayOffset = 0; dayOffset < 7; dayOffset++) {
          final dayData = weekPrayerData[dayOffset];
          final rawTime = _timeForPrayer(dayData, name);
          final timeStr = (rawTime.isNotEmpty ? rawTime : entry.value)
              .trim()
              .split(' ')[0];
          final parts = timeStr.split(':');
          if (parts.length < 2) continue;

          final hour = int.tryParse(parts[0]);
          final minute = int.tryParse(parts[1]);
          if (hour == null || minute == null) continue;

          final scheduledDate = DateTime(
            now.year,
            now.month,
            now.day + dayOffset,
            hour,
            minute,
          );

          if (!scheduledDate.isAfter(now)) continue;

          final tzDateTime = tz.TZDateTime.from(scheduledDate, tz.local);
          final notificationId = id + (dayOffset * 10);

          // === ADHAN — native AlarmManager → MediaPlayer + silent notification ===
          if (prayerAdhanMode != 'off') {
            try {
              await AdhanNativeController.instance.schedulePrayerAlarm(
                id: notificationId,
                time: scheduledDate,
                mp3ResName: getAdhanSound(name),
                prayerName: localizedName,
                enableVibration: prayerAdhanMode != 'silent',
              );
            } catch (_) {}
          }

          // === PRE-ADHAN NOTIFICATION (Native AlarmManager with Flutter backup) ===
          if (preAdhanMins > 0 && preAdhanAlertMode != 'off') {
            final preAzanTime = scheduledDate.subtract(
              Duration(minutes: preAdhanMins),
            );
            if (preAzanTime.isAfter(now)) {
              final preNotificationId = notificationId + 2000;
              bool scheduledNatively = false;

              try {
                await AdhanNativeController.instance.schedulePreAdhanAlarm(
                  id: preNotificationId,
                  time: preAzanTime,
                  prayerName: localizedName,
                  minutesBefore: preAdhanMins,
                  alertMode: preAdhanAlertMode,
                );
                scheduledNatively = true;
              } catch (_) {}

              if (!scheduledNatively) {
                final tzPreDateTime = tz.TZDateTime.from(preAzanTime, tz.local);
                final isSound =
                    preAdhanAlertMode != 'silent' &&
                    preAdhanAlertMode != 'vibrate';
                final preAndroidDetails = AndroidNotificationDetails(
                  getNotificationChannelId(isSound),
                  'Pre-Adhan Alerts',
                  channelDescription: 'Reminders before prayer time',
                  importance: Importance.max,
                  priority: Priority.high,
                  playSound: isSound,
                  sound: isSound ? getNotificationSound() : null,
                  enableVibration: preAdhanAlertMode != 'silent',
                  vibrationPattern: preAdhanAlertMode != 'silent'
                      ? Int64List.fromList([0, 500, 200, 500, 200, 200])
                      : null,
                  icon: 'ic_notification',
                  color: const Color(0xFF0F766E),
                  visibility: NotificationVisibility.public,
                  audioAttributesUsage: AudioAttributesUsage.alarm,
                );

                final preDetails = NotificationDetails(
                  android: preAndroidDetails,
                  iOS: const DarwinNotificationDetails(
                    presentAlert: true,
                    presentSound: true,
                  ),
                );

                final preMinUnit = (preAdhanMins >= 3 && preAdhanMins <= 10)
                    ? 'دقائق'
                    : 'دقيقة';
                final preEnUnit = preAdhanMins == 1 ? 'minute' : 'minutes';
                try {
                  await _notificationsPlugin.zonedSchedule(
                    id: preNotificationId,
                    title: isAr ? 'اقترب موعد الأذان' : 'Adhan is approaching',
                    body: isAr
                        ? 'بقي $preAdhanMins $preMinUnit على أذان $localizedName.'
                        : '$preAdhanMins $preEnUnit remaining until $localizedName Adhan.',
                    scheduledDate: tzPreDateTime,
                    notificationDetails: preDetails,
                    androidScheduleMode:
                        AndroidScheduleMode.exactAllowWhileIdle,
                    payload: 'prayer_times',
                  );
                } catch (_) {}
              }
            }
          }

          // === EARLY PRE-ADHAN REMINDER (Reminder 2 / Early Alert) ===
          final pLower = name.toLowerCase();
          final bool earlyEnabled = storage.getBool(
            'pre_adhan_${pLower}_early_enabled',
            defaultValue: false,
          );
          final int earlyMins = storage.getInt(
            'pre_adhan_${pLower}_early_minutes',
            defaultValue: pLower == 'fajr' ? 45 : 30,
          );
          final String earlyMode = storage.getString(
            'pre_adhan_${pLower}_early_mode',
            defaultValue: preAdhanAlertMode,
          );

          if (earlyEnabled && earlyMins > 0 && earlyMode != 'off') {
            final earlyTime = scheduledDate.subtract(
              Duration(minutes: earlyMins),
            );
            if (earlyTime.isAfter(now)) {
              final earlyNotifId = notificationId + 2500;
              bool scheduledNatively = false;

              try {
                await AdhanNativeController.instance.schedulePreAdhanAlarm(
                  id: earlyNotifId,
                  time: earlyTime,
                  prayerName: '⏰ $localizedName',
                  minutesBefore: earlyMins,
                  alertMode: earlyMode,
                );
                scheduledNatively = true;
              } catch (_) {}

              if (!scheduledNatively) {
                final tzEarlyDateTime = tz.TZDateTime.from(earlyTime, tz.local);
                final isEarlySound =
                    earlyMode != 'silent' && earlyMode != 'vibrate';
                final earlyAndroidDetails = AndroidNotificationDetails(
                  getNotificationChannelId(isEarlySound),
                  'Pre-Adhan Alerts',
                  channelDescription: 'Reminders before prayer time',
                  importance: Importance.max,
                  priority: Priority.high,
                  playSound: isEarlySound,
                  sound: isEarlySound ? getNotificationSound() : null,
                  enableVibration: earlyMode != 'silent',
                  vibrationPattern: earlyMode != 'silent'
                      ? Int64List.fromList([0, 500, 200, 500, 200, 200])
                      : null,
                  icon: 'ic_notification',
                  color: const Color(0xFF0F766E),
                  visibility: NotificationVisibility.public,
                  audioAttributesUsage: AudioAttributesUsage.alarm,
                );

                final earlyMinUnit = (earlyMins >= 3 && earlyMins <= 10)
                    ? 'دقائق'
                    : 'دقيقة';
                final earlyEnUnit = earlyMins == 1 ? 'minute' : 'minutes';
                try {
                  await _notificationsPlugin.zonedSchedule(
                    id: earlyNotifId,
                    title: isAr
                        ? '⏰ تنبيه مبكر للصلاة'
                        : '⏰ Early Prayer Reminder',
                    body: isAr
                        ? 'بقي $earlyMins $earlyMinUnit على أذان صلاة $localizedName.'
                        : '$earlyMins $earlyEnUnit remaining until $localizedName Adhan.',
                    scheduledDate: tzEarlyDateTime,
                    notificationDetails: NotificationDetails(
                      android: earlyAndroidDetails,
                      iOS: const DarwinNotificationDetails(
                        presentAlert: true,
                        presentSound: true,
                      ),
                    ),
                    androidScheduleMode:
                        AndroidScheduleMode.exactAllowWhileIdle,
                    payload: 'prayer_times',
                  );
                } catch (_) {}
              }
            }
          }

          // === POST-ADHAN / IQAMAH REMINDER (Reminder 3 / Follow-up Alert) ===
          final bool iqamahEnabled = storage.getBool(
            'pre_adhan_${pLower}_iqamah_enabled',
            defaultValue: false,
          );
          final int iqamahMins = storage.getInt(
            'pre_adhan_${pLower}_iqamah_minutes',
            defaultValue: pLower == 'maghrib'
                ? 10
                : (pLower == 'fajr' ? 25 : 15),
          );
          final String iqamahMode = storage.getString(
            'pre_adhan_${pLower}_iqamah_mode',
            defaultValue: preAdhanAlertMode,
          );

          if (iqamahEnabled && iqamahMins > 0 && iqamahMode != 'off') {
            final iqamahTime = scheduledDate.add(Duration(minutes: iqamahMins));
            if (iqamahTime.isAfter(now)) {
              final iqamahNotifId = notificationId + 2800;
              bool scheduledNatively = false;

              try {
                await AdhanNativeController.instance.schedulePreAdhanAlarm(
                  id: iqamahNotifId,
                  time: iqamahTime,
                  prayerName: '🕌 $localizedName',
                  minutesBefore: -iqamahMins,
                  alertMode: iqamahMode,
                );
                scheduledNatively = true;
              } catch (_) {}

              if (!scheduledNatively) {
                final tzIqamahDateTime = tz.TZDateTime.from(
                  iqamahTime,
                  tz.local,
                );
                final isIqamahSound =
                    iqamahMode != 'silent' && iqamahMode != 'vibrate';
                final iqamahAndroidDetails = AndroidNotificationDetails(
                  getNotificationChannelId(isIqamahSound),
                  'Pre-Adhan Alerts',
                  channelDescription: 'Reminders before prayer time',
                  importance: Importance.max,
                  priority: Priority.high,
                  playSound: isIqamahSound,
                  sound: isIqamahSound ? getNotificationSound() : null,
                  enableVibration: iqamahMode != 'silent',
                  vibrationPattern: iqamahMode != 'silent'
                      ? Int64List.fromList([0, 500, 200, 500, 200, 200])
                      : null,
                  icon: 'ic_notification',
                  color: const Color(0xFF0F766E),
                  visibility: NotificationVisibility.public,
                  audioAttributesUsage: AudioAttributesUsage.alarm,
                );

                try {
                  await _notificationsPlugin.zonedSchedule(
                    id: iqamahNotifId,
                    title: isAr ? '🕌 إقامة الصلاة' : '🕌 Iqamah Reminder',
                    body: isAr
                        ? 'حان الآن موعد إقامة صلاة $localizedName.'
                        : 'It is now time for $localizedName prayer Iqamah.',
                    scheduledDate: tzIqamahDateTime,
                    notificationDetails: NotificationDetails(
                      android: iqamahAndroidDetails,
                      iOS: const DarwinNotificationDetails(
                        presentAlert: true,
                        presentSound: true,
                      ),
                    ),
                    androidScheduleMode:
                        AndroidScheduleMode.exactAllowWhileIdle,
                    payload: 'prayer_times',
                  );
                } catch (_) {}
              }
            }
          }

          // === JUMU'AH SPECIAL REMINDER ===
          if (name == 'Dhuhr' && scheduledDate.weekday == DateTime.friday) {
            final jumuahEnabled = storage.getBool(
              'jumuah_reminder',
              defaultValue: true,
            );
            final jumuahMins = storage.getInt(
              'jumuah_minutes_before',
              defaultValue: 60,
            );
            if (jumuahEnabled) {
              final jumuahTime = scheduledDate.subtract(
                Duration(minutes: jumuahMins),
              );
              if (jumuahTime.isAfter(now)) {
                try {
                  await AdhanNativeController.instance.schedulePreAdhanAlarm(
                    id: notificationId + 4000,
                    time: jumuahTime,
                    prayerName: isAr ? '🕌 الجمعة' : '🕌 Jumu\'ah',
                    minutesBefore: jumuahMins,
                    alertMode: preAdhanAlertMode,
                  );
                } catch (_) {}
              }
            }
          }

          // === ESCALATING END-OF-WINDOW REMINDERS (Strict Islamic Fiqh Calculation) ===
          final bool escalatingEnabled = storage.getBool(
            'escalating_reminders',
            defaultValue: false,
          );
          if (escalatingEnabled) {
            try {
              final sunriseDt = _parsePrayerToday(
                scheduledDate,
                dayData.sunrise,
              );
              final asrDt = _parsePrayerToday(scheduledDate, dayData.asr);
              final maghribDt = _parsePrayerToday(
                scheduledDate,
                dayData.maghrib,
              );
              final ishaDt = _parsePrayerToday(scheduledDate, dayData.isha);

              final ishaFiqh = storage.getString(
                'isha_end_window_fiqh',
                defaultValue: 'shafi',
              );

              // Calculate Night Duration = Next Fajr - Maghrib
              final nextDayFajrDt = _parsePrayerToday(
                DateTime(
                  scheduledDate.year,
                  scheduledDate.month,
                  scheduledDate.day + 1,
                ),
                weekPrayerData[dayOffset + 1].fajr,
              );
              final nightDurationMs = nextDayFajrDt
                  .difference(maghribDt)
                  .inMilliseconds;

              // Shafi'i/Majority = Midnight (1/2 of night), Hanafi = First Third (1/3 of night)
              final ishaEndDt = (ishaFiqh == 'hanafi')
                  ? maghribDt.add(Duration(milliseconds: nightDurationMs ~/ 3))
                  : maghribDt.add(Duration(milliseconds: nightDurationMs ~/ 2));

              // Fiqh End-of-Window Alert Times (15 mins before preferred window ends):
              // 1. Fajr: ends at Sunrise (الشروق)
              // 2. Dhuhr: ends at Asr (العصر)
              // 3. Asr: preferred window ends at Yellowing of Sun / اصفرار الشمس (15m before Maghrib)
              // 4. Maghrib: ends at Isha (العشاء)
              // 5. Isha: preferred window ends at Midnight (Shafi'i) or 1/3 Night (Hanafi)

              DateTime? targetAlertTime;
              String alertLabel = '';

              switch (name.toLowerCase()) {
                case 'fajr':
                  targetAlertTime = sunriseDt.subtract(
                    const Duration(minutes: 15),
                  );
                  alertLabel = isAr
                      ? '⚠️ ينتهي وقت صلاة الفجر (الشروق) قريباً'
                      : '⚠️ Fajr time ending soon (Sunrise)';
                  break;
                case 'dhuhr':
                  targetAlertTime = asrDt.subtract(const Duration(minutes: 15));
                  alertLabel = isAr
                      ? '⚠️ ينتهي وقت صلاة الظهر قريباً'
                      : '⚠️ Dhuhr time ending soon';
                  break;
                case 'asr':
                  targetAlertTime = maghribDt.subtract(
                    const Duration(minutes: 30),
                  );
                  alertLabel = isAr
                      ? '⚠️ ينتهي وقت صلاة العصر المستحب (اصفرار الشمس) قريباً'
                      : '⚠️ Asr preferred time ending soon';
                  break;
                case 'maghrib':
                  targetAlertTime = ishaDt.subtract(
                    const Duration(minutes: 15),
                  );
                  alertLabel = isAr
                      ? '⚠️ ينتهي وقت صلاة المغرب قريباً'
                      : '⚠️ Maghrib time ending soon';
                  break;
                case 'isha':
                  targetAlertTime = ishaEndDt.subtract(
                    const Duration(minutes: 15),
                  );
                  alertLabel = (ishaFiqh == 'hanafi')
                      ? (isAr
                            ? '⚠️ ينتهي وقت صلاة العشاء المستحب (ثلث الليل) قريباً'
                            : '⚠️ Isha preferred time ending soon (1/3 Night)')
                      : (isAr
                            ? '⚠️ ينتهي وقت صلاة العشاء المستحب (منتصف الليل) قريباً'
                            : '⚠️ Isha preferred time ending soon (Midnight)');
                  break;
              }

              if (targetAlertTime != null &&
                  targetAlertTime.isAfter(now) &&
                  alertLabel.isNotEmpty) {
                await AdhanNativeController.instance.schedulePreAdhanAlarm(
                  id: notificationId + 6000,
                  time: targetAlertTime,
                  prayerName: alertLabel,
                  minutesBefore: 15,
                  alertMode: preAdhanAlertMode,
                );
              }
            } catch (_) {}
          }

          // === RAMADAN: IMSAK & IFTAR ===
          final isRamadan =
              int.tryParse(dayData.hijriMonth) == 9 ||
              dayData.hijriMonth.toLowerCase().contains('ramadan') ||
              dayData.hijriMonth.contains('رمضان');
          if (isRamadan) {
            final imsakEnabled = storage.getBool(
              'ramadan_imsak_enabled',
              defaultValue: true,
            );
            final imsakOffset = storage.getInt(
              'ramadan_imsak_offset',
              defaultValue: 15,
            );
            final iftarEnabled = storage.getBool(
              'ramadan_iftar_enabled',
              defaultValue: true,
            );
            final taraweehEnabled = storage.getBool(
              'ramadan_taraweeh_enabled',
              defaultValue: true,
            );

            if (imsakEnabled && name == 'Fajr') {
              final imsakTime = scheduledDate.subtract(
                Duration(minutes: imsakOffset),
              );
              final fajrAdhanWillPlay =
                  alertFajr && prayerAdhanMode == 'sound';
              // If offset == 0 and Fajr Adhan already fires, keep Imsak silent so two sounds never overlap.
              final shouldPlayChime =
                  !(imsakOffset == 0 && fajrAdhanWillPlay);
              if (imsakTime.isAfter(now)) {
                final tzImsakTime = tz.TZDateTime.from(imsakTime, tz.local);
                try {
                  await _notificationsPlugin.zonedSchedule(
                    id: notificationId + 7000,
                    title: isAr ? 'سحور / إمساك' : 'Suhoor / Imsak',
                    body: imsakOffset > 0
                        ? (isAr
                              ? 'تبقّى $imsakOffset دقيقة على أذان الفجر — اختم سحورك.'
                              : '$imsakOffset mins left until Fajr — wrap up Suhoor.')
                        : (isAr
                              ? 'حان وقت الإمساك عن الطعام.'
                              : 'Time to stop eating for the fast.'),
                    scheduledDate: tzImsakTime,
                    notificationDetails: NotificationDetails(
                      android: AndroidNotificationDetails(
                        'ramadan_imsak',
                        'Ramadan Imsak',
                        channelDescription:
                            'Imsak (Suhoor) alerts during Ramadan',
                        importance: Importance.max,
                        priority: Priority.high,
                        playSound: shouldPlayChime,
                        sound: shouldPlayChime
                            ? const RawResourceAndroidNotificationSound(
                                'prayer_reminder_call',
                              )
                            : null,
                        enableVibration: true,
                        vibrationPattern: Int64List.fromList([
                          0,
                          500,
                          200,
                          500,
                          200,
                          200,
                        ]),
                        icon: 'ic_notification',
                        color: const Color(0xFF0F766E),
                        audioAttributesUsage: AudioAttributesUsage.alarm,
                      ),
                    ),
                    androidScheduleMode:
                        AndroidScheduleMode.exactAllowWhileIdle,
                    payload: 'prayer_times',
                  );
                } catch (_) {}
              }
            }

            if (iftarEnabled && name == 'Maghrib') {
              if (scheduledDate.isAfter(now)) {
                try {
                  await _notificationsPlugin.zonedSchedule(
                    id: notificationId + 8000,
                    title: isAr ? 'إفطار' : 'Iftar',
                    body: isAr
                        ? 'حان وقت الإفطار، اللهم لك صمت وعلى رزقك أفطرت.'
                        : 'Time to break your fast. O Allah, for You I fasted and with Your provision I break my fast.',
                    scheduledDate: tzDateTime,
                    notificationDetails: NotificationDetails(
                      android: AndroidNotificationDetails(
                        'ramadan_iftar',
                        'Ramadan Iftar',
                        channelDescription:
                            'Iftar (breaking fast) alerts during Ramadan',
                        importance: Importance.max,
                        priority: Priority.high,
                        playSound:
                            prayerAdhanMode != 'silent' &&
                            prayerAdhanMode != 'vibrate',
                        sound:
                            (prayerAdhanMode != 'silent' &&
                                prayerAdhanMode != 'vibrate')
                            ? const RawResourceAndroidNotificationSound(
                                'prayer_reminder_call',
                              )
                            : null,
                        enableVibration: true,
                        vibrationPattern: Int64List.fromList([
                          0,
                          500,
                          200,
                          500,
                          200,
                          200,
                        ]),
                        icon: 'ic_notification',
                        color: const Color(0xFF0F766E),
                        audioAttributesUsage: AudioAttributesUsage.alarm,
                      ),
                    ),
                    androidScheduleMode:
                        AndroidScheduleMode.exactAllowWhileIdle,
                    payload: 'prayer_times',
                  );
                } catch (_) {}
              }
            }

            if (taraweehEnabled && name == 'Isha') {
              final taraweehTime = scheduledDate.add(
                const Duration(minutes: 15),
              );
              if (taraweehTime.isAfter(now)) {
                final tzTaraweehTime = tz.TZDateTime.from(taraweehTime, tz.local);
                try {
                  await _notificationsPlugin.zonedSchedule(
                    id: notificationId + 7500,
                    title: isAr ? 'صلاة التراويح 🌙' : 'Taraweeh Prayer 🌙',
                    body: isAr
                        ? 'حان وقت الاستعداد لصلاة التراويح وقيام رمضان.'
                        : 'Prepare for Taraweeh & Qiyam al-Layl tonight.',
                    scheduledDate: tzTaraweehTime,
                    notificationDetails: const NotificationDetails(
                      android: AndroidNotificationDetails(
                        'ramadan_taraweeh',
                        'Ramadan Taraweeh',
                        channelDescription: 'Taraweeh prayer reminders during Ramadan',
                        importance: Importance.high,
                        priority: Priority.high,
                        icon: 'ic_notification',
                        color: Color(0xFF0F766E),
                      ),
                    ),
                    androidScheduleMode:
                        AndroidScheduleMode.exactAllowWhileIdle,
                    payload: 'prayer_times',
                  );
                } catch (_) {}
              }
            }
          }

          // === ISLAMIC EVENTS REMINDERS ===
          if (name == 'Fajr' && dayOffset == 0) {
            _scheduleIslamicEvents(storage, now, isAr);
          }

          // === PRAYER TRACKER REMINDER (15 mins before next prayer) ===
          final trackerReminderEnabled = storage.getBool(
            'prayer_tracker_reminder',
            defaultValue: true,
          );
          final prevPrayerKeys = {
            'Fajr': 'isha',
            'Dhuhr': 'fajr',
            'Asr': 'dhuhr',
            'Maghrib': 'asr',
            'Isha': 'maghrib',
          };

          final prevPrayerKey = prevPrayerKeys[name];
          if (trackerReminderEnabled && prevPrayerKey != null) {
            final trackerTime = scheduledDate.subtract(
              const Duration(minutes: 15),
            );
            if (trackerTime.isAfter(now)) {
              final tzTrackerTime = tz.TZDateTime.from(trackerTime, tz.local);
              final trackerNotificationId = notificationId + 5000;

              final prevPrayerNameAr = _arabicPrayerName(prevPrayerKey);
              final prevPrayerNameEn =
                  prevPrayerKey[0].toUpperCase() + prevPrayerKey.substring(1);
              final prevPrayerName = isAr ? prevPrayerNameAr : prevPrayerNameEn;

              final targetDateForTracker = name == 'Fajr'
                  ? scheduledDate.subtract(const Duration(days: 1))
                  : scheduledDate;
              final dateStr = DateFormat(
                'yyyy-MM-dd',
              ).format(targetDateForTracker);

              final trackerDetails = NotificationDetails(
                android: AndroidNotificationDetails(
                  'tracker_channel',
                  'Prayer Tracker',
                  channelDescription: 'Reminders to log your prayers',
                  importance: Importance.high,
                  priority: Priority.high,
                  actions: [
                    AndroidNotificationAction(
                      'action_prayed',
                      isAr ? 'صُليت' : 'Prayed',
                      showsUserInterface: false,
                      cancelNotification: true,
                    ),
                    AndroidNotificationAction(
                      'action_missed',
                      isAr ? 'فائتة' : 'Missed',
                      showsUserInterface: false,
                      cancelNotification: true,
                    ),
                  ],
                ),
              );

              try {
                await _notificationsPlugin.zonedSchedule(
                  id: trackerNotificationId,
                  title: isAr
                      ? 'هل صليت $prevPrayerName اليوم؟'
                      : 'Did you pray $prevPrayerName today?',
                  body: isAr ? 'سجل صلاتك الآن.' : 'Log your prayer now.',
                  scheduledDate: tzTrackerTime,
                  notificationDetails: trackerDetails,
                  androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
                  payload: 'tracker:$dateStr:$prevPrayerKey',
                );
              } catch (_) {}
            }
          }
        }
        id++;
      }
      try {
        await OfflinePrayerService.syncHomeWidgets(
          isArabic: TranslationService.isArabic,
        );
      } catch (_) {}
    } finally {
      _isScheduling = false;
      if (_pendingReschedule &&
          _pendingPrayerData != null &&
          _pendingStorage != null) {
        final nextData = _pendingPrayerData!;
        final nextStorage = _pendingStorage!;
        _pendingReschedule = false;
        _pendingPrayerData = null;
        _pendingStorage = null;
        unawaited(schedulePrayerAlarms(nextData, nextStorage));
      }
    }
  }

  static String arabicPrayerName(String englishName) {
    switch (englishName.toLowerCase()) {
      case 'fajr':
        return 'الفجر';
      case 'sunrise':
        return 'الشروق';
      case 'dhuhr':
        return 'الظهر';
      case 'asr':
        return 'العصر';
      case 'maghrib':
        return 'المغرب';
      case 'isha':
        return 'العشاء';
      default:
        return englishName;
    }
  }

  static String formatMinutesGrammar(int minutes, bool isArabic) {
    final abs = minutes.abs();
    if (!isArabic) return '$abs minute${abs == 1 ? '' : 's'}';
    if (abs == 1) return 'دقيقة واحدة';
    if (abs == 2) return 'دقيقتين';
    if (abs >= 3 && abs <= 10) return '$abs دقائق';
    return '$abs دقيقة';
  }

  String _arabicPrayerName(String englishName) => arabicPrayerName(englishName);

  Future<void> scheduleDailyReminders(StorageService storage) async {
    // Cancel previous notifications
    await _notificationsPlugin.cancel(id: 3000); // Morning Azkar
    await _notificationsPlugin.cancel(id: 3001); // Evening Azkar
    for (int i = 0; i < 7; i++) {
      await _notificationsPlugin.cancel(
        id: 3002 + i,
      ); // Today's Verse (next 7 days)
    }

    final now = DateTime.now();
    final isAr = isNotificationArabic(storage);

    const AndroidNotificationDetails androidDetails =
        AndroidNotificationDetails(
          'daily_reminders_channel_id',
          'Daily Reminders',
          channelDescription:
              'Notifications for daily Azkar and verse reminders',
          importance: Importance.max,
          priority: Priority.high,
          playSound: true,
          icon: 'ic_notification',
          color: Color(0xFF0F766E),
          styleInformation: BigTextStyleInformation(''),
        );

    const DarwinNotificationDetails iosDetails = DarwinNotificationDetails(
      presentAlert: true,
      presentSound: true,
    );

    const NotificationDetails notificationDetails = NotificationDetails(
      android: androidDetails,
      iOS: iosDetails,
    );

    // 1. Morning Azkar — scheduled after Fajr
    if (storage.getBool('morning_azkar_reminder', defaultValue: true)) {
      final rawFajr = storage.getString('widget_prayer_fajr_24h');
      final fajrStr = rawFajr.isNotEmpty
          ? rawFajr
          : storage.getString('widget_prayer_fajr');
      final hm = parseTimeToHourMinute(fajrStr);
      DateTime scheduledTime = hm != null
          ? DateTime(now.year, now.month, now.day, hm.$1, hm.$2)
              .add(const Duration(minutes: 15))
          : DateTime(now.year, now.month, now.day, 7, 0);
      final tzDateTime = _nextOccurrence(scheduledTime);
      try {
        await _notificationsPlugin.zonedSchedule(
          id: 3000,
          title: isAr ? 'أذكار الصباح ☀️' : 'Morning Azkar ☀️',
          body: isAr
              ? 'اقرأ أذكار الصباح لتبدأ يومك ببركة وحفظ.'
              : 'Read your morning Adhkar to start your day with blessing.',
          scheduledDate: tzDateTime,
          notificationDetails: notificationDetails,
          androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
          matchDateTimeComponents: DateTimeComponents.time,
          payload: 'azkar_morning',
        );
      } catch (_) {
        await _notificationsPlugin.zonedSchedule(
          id: 3000,
          title: isAr ? 'أذكار الصباح ☀️' : 'Morning Azkar ☀️',
          body: isAr
              ? 'اقرأ أذكار الصباح لتبدأ يومك ببركة وحفظ.'
              : 'Read your morning Adhkar to start your day with blessing.',
          scheduledDate: tzDateTime,
          notificationDetails: notificationDetails,
          androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
          matchDateTimeComponents: DateTimeComponents.time,
          payload: 'azkar_morning',
        );
      }
    }

    // 2. Evening Azkar — scheduled after Maghrib (handles both 24h and 12h AM/PM strings)
    if (storage.getBool('evening_azkar_reminder', defaultValue: true)) {
      final rawMaghrib = storage.getString('widget_prayer_maghrib_24h');
      final maghribStr = rawMaghrib.isNotEmpty
          ? rawMaghrib
          : storage.getString('widget_prayer_maghrib');
      final hm = parseTimeToHourMinute(maghribStr);
      DateTime scheduledTime = hm != null
          ? DateTime(now.year, now.month, now.day, hm.$1, hm.$2)
              .add(const Duration(minutes: 15))
          : DateTime(now.year, now.month, now.day, 17, 0);
      final tzDateTime = _nextOccurrence(scheduledTime);
      try {
        await _notificationsPlugin.zonedSchedule(
          id: 3001,
          title: isAr ? 'أذكار المساء 🌙' : 'Evening Azkar 🌙',
          body: isAr
              ? 'حان وقت أذكار المساء لطمأنينة وحفظ.'
              : 'It is time for evening Adhkar for peace and protection.',
          scheduledDate: tzDateTime,
          notificationDetails: notificationDetails,
          androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
          matchDateTimeComponents: DateTimeComponents.time,
          payload: 'azkar_evening',
        );
      } catch (_) {
        await _notificationsPlugin.zonedSchedule(
          id: 3001,
          title: isAr ? 'أذكار المساء 🌙' : 'Evening Azkar 🌙',
          body: isAr
              ? 'حان وقت أذكار المساء لطمأنينة وحفظ.'
              : 'It is time for evening Adhkar for peace and protection.',
          scheduledDate: tzDateTime,
          notificationDetails: notificationDetails,
          androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
          matchDateTimeComponents: DateTimeComponents.time,
          payload: 'azkar_evening',
        );
      }
    }

    // 3. Today's Verse Reminder
    if (storage.getBool('todays_verse_reminder', defaultValue: true)) {
      final isArabic = isAr;
      for (int i = 0; i < 7; i++) {
        final scheduledTime = DateTime(
          now.year,
          now.month,
          now.day,
          9,
          0,
        ).add(Duration(days: i)); // 9:00 AM
        if (scheduledTime.isBefore(now)) continue;
        final tzDateTime = tz.TZDateTime.from(scheduledTime, tz.local);

        final index = (now.day + i) % QuranVersesData.verses.length;
        final verseObj = QuranVersesData.verses[index];
        final verseBody = verseObj.getDisplayString(isArabic);

        final AndroidNotificationDetails verseAndroidDetails =
            AndroidNotificationDetails(
              'daily_verse_channel_id',
              'Daily Verse',
              channelDescription: 'Notifications for daily Quranic verses',
              importance: Importance.max,
              priority: Priority.high,
              playSound: true,
              icon: 'ic_notification',
              color: const Color(0xFF0F766E),
              styleInformation: BigTextStyleInformation(
                verseBody,
                contentTitle: isArabic ? 'آية اليوم 📖' : "Today's Verse 📖",
                summaryText: isArabic ? 'آية اليوم' : "Today's Verse",
              ),
            );

        final NotificationDetails verseNotificationDetails =
            NotificationDetails(android: verseAndroidDetails, iOS: iosDetails);

        final versePayload =
            'quran_verse:${verseObj.surahNumber}:${verseObj.ayahNumber}';
        try {
          await _notificationsPlugin.zonedSchedule(
            id: 3002 + i,
            title: isArabic ? 'آية اليوم 📖' : "Today's Verse 📖",
            body: verseBody,
            scheduledDate: tzDateTime,
            notificationDetails: verseNotificationDetails,
            androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
            payload: versePayload,
          );
        } catch (_) {
          await _notificationsPlugin.zonedSchedule(
            id: 3002 + i,
            title: isArabic ? 'آية اليوم 📖' : "Today's Verse 📖",
            body: verseBody,
            scheduledDate: tzDateTime,
            notificationDetails: verseNotificationDetails,
            androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
            payload: versePayload,
          );
        }
      }
    }
  }

  void _scheduleIslamicEvents(StorageService storage, DateTime now, bool isAr) {
    if (!storage.getBool('islamic_events_enabled', defaultValue: true)) {
      for (int id = 9000; id <= 9015; id++) {
        unawaited(_notificationsPlugin.cancel(id: id));
      }
      return;
    }

    final hijriOffset = storage.getInt('hijri_day_offset', defaultValue: 0);
    final today = DateTime(now.year, now.month, now.day);
    final hNow = HijriCalendar.fromDate(
      DateTime(today.year, today.month, today.day + hijriOffset),
    );

    const events = <(int m, int d, int hour, String ar, String en)>[
      (1, 1, 9, 'رأس السنة الهجرية', 'Islamic New Year'),
      (1, 9, 9, 'تاسوعاء', "Tasu'a"),
      (1, 10, 9, 'يوم عاشوراء', 'Day of Ashura'),
      (9, 1, 9, 'بداية شهر رمضان المبارك', 'Start of Ramadan'),
      (
        9,
        20,
        17,
        'بداية العشر الأواخر من رمضان (تحري ليلة القدر)',
        'Last 10 Nights of Ramadan (Seek Laylat al-Qadr)',
      ),
      (10, 1, 7, 'عيد الفطر المبارك', 'Eid al-Fitr'),
      (12, 1, 9, 'بداية عشر ذي الحجة', 'First 10 Days of Dhu al-Hijjah'),
      (12, 9, 9, 'يوم عرفة', 'Day of Arafah'),
      (12, 10, 7, 'عيد الأضحى المبارك', 'Eid al-Adha'),
    ];

    int eventId = 9000;
    for (final (m, d, hour, titleAr, titleEn) in events) {
      DateTime? targetDt;
      for (int yearOffset = 0; yearOffset <= 1; yearOffset++) {
        try {
          final rawGreg = HijriCalendar().hijriToGregorian(
            hNow.hYear + yearOffset,
            m,
            d,
          );
          final candidate = DateTime(
            rawGreg.year,
            rawGreg.month,
            rawGreg.day - hijriOffset,
            hour,
            0,
          );
          if (candidate.isAfter(now)) {
            targetDt = candidate;
            break;
          }
        } catch (_) {}
      }
      if (targetDt == null) {
        eventId++;
        continue;
      }

      final tzEventTime = tz.TZDateTime.from(targetDt, tz.local);
      try {
        unawaited(
          _notificationsPlugin.zonedSchedule(
            id: eventId,
            title: isAr ? titleAr : titleEn,
            body: isAr ? 'ذكرى إسلامية مباركة' : 'Blessed Islamic occasion',
            scheduledDate: tzEventTime,
            notificationDetails: const NotificationDetails(
              android: AndroidNotificationDetails(
                'islamic_events',
                'Islamic Events',
                channelDescription: 'Reminders for Islamic holidays and events',
                importance: Importance.high,
                priority: Priority.high,
                icon: 'ic_notification',
                color: Color(0xFF0F766E),
              ),
            ),
            androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
            payload: 'islamic_event',
          ),
        );
      } catch (_) {}
      eventId++;
    }
  }

  tz.TZDateTime _nextOccurrence(DateTime dt) {
    final now = DateTime.now();
    var scheduled = dt;
    if (scheduled.isBefore(now)) {
      scheduled = scheduled.add(const Duration(days: 1));
    }
    return tz.TZDateTime.from(scheduled, tz.local);
  }
}
