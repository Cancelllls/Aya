import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

class AdhanNativeController {
  AdhanNativeController._();
  static final AdhanNativeController instance = AdhanNativeController._();

  final MethodChannel _channel = const MethodChannel('com.adhan.app/alarm');

  Future<bool> schedulePrayerAlarm({
    required int id,
    required DateTime time,
    required String mp3ResName,
    required String prayerName,
    bool enableVibration = true,
  }) async {
    try {
      await _channel.invokeMethod('scheduleExactAlarm', {
        'id': id,
        'timestamp': time.millisecondsSinceEpoch,
        'mp3ResName': mp3ResName,
        'prayerName': prayerName,
        'enableVibration': enableVibration,
      });
      return true;
    } on PlatformException catch (e) {
      debugPrint("Failed to schedule native alarm: '${e.message}'.");
      return false;
    }
  }

  Future<bool> schedulePreAdhanAlarm({
    required int id,
    required DateTime time,
    required String prayerName,
    required int minutesBefore,
    String alertMode = 'vibrate',
  }) async {
    try {
      await _channel.invokeMethod('schedulePreAdhanAlarm', {
        'id': id,
        'timestamp': time.millisecondsSinceEpoch,
        'prayerName': prayerName,
        'minutesBefore': minutesBefore,
        'alertMode': alertMode,
      });
      return true;
    } on PlatformException catch (e) {
      debugPrint("Failed to schedule pre-adhan native alarm: '${e.message}'.");
      return false;
    }
  }

  Future<bool> cancelAlarm({required int id}) async {
    try {
      await _channel.invokeMethod('cancelAlarm', {'id': id});
      return true;
    } on PlatformException catch (e) {
      debugPrint("Failed to cancel native alarm: '${e.message}'.");
      return false;
    }
  }

  Future<bool> cancelAllAlarms() async {
    try {
      await _channel.invokeMethod('cancelAllAlarms');
      return true;
    } on PlatformException catch (e) {
      debugPrint("Failed to cancel all native alarms: '${e.message}'.");
      return false;
    }
  }

  Future<List<Map<dynamic, dynamic>>> getScheduledAlarms() async {
    try {
      final List<dynamic>? res = await _channel.invokeListMethod('getScheduledAlarms');
      if (res != null) {
        return res.cast<Map<dynamic, dynamic>>();
      }
    } on PlatformException catch (e) {
      debugPrint("Failed to get scheduled alarms: '${e.message}'.");
    }
    return [];
  }

  Future<bool> requestOemAutostart() async {
    try {
      await _channel.invokeMethod('openOemAutoStartSettings');
      return true;
    } on PlatformException catch (e) {
      debugPrint("Failed to open OEM autostart settings: '${e.message}'.");
      return false;
    }
  }
}
