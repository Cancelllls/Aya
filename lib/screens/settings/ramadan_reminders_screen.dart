import 'package:flutter/material.dart';
import '../../services/storage_service.dart';
import '../../services/translation_service.dart';
import '../../services/notification_service.dart';
import '../../services/api_service.dart';
import '../../models/prayer_models.dart';

class RamadanRemindersScreen extends StatefulWidget {
  final StorageService storage;

  const RamadanRemindersScreen({super.key, required this.storage});

  @override
  State<RamadanRemindersScreen> createState() => _RamadanRemindersScreenState();
}

class _RamadanRemindersScreenState extends State<RamadanRemindersScreen> {
  late bool _imsakEnabled;
  late int _imsakOffset;
  late bool _iftarEnabled;
  late bool _taraweehEnabled;

  @override
  void initState() {
    super.initState();
    _imsakEnabled = widget.storage.getBool(
      'ramadan_imsak_enabled',
      defaultValue: true,
    );
    _imsakOffset = widget.storage.getInt(
      'ramadan_imsak_offset',
      defaultValue: 15,
    );
    _iftarEnabled = widget.storage.getBool(
      'ramadan_iftar_enabled',
      defaultValue: true,
    );
    _taraweehEnabled = widget.storage.getBool(
      'ramadan_taraweeh_enabled',
      defaultValue: true,
    );
  }

  Future<void> _rescheduleAlarms() async {
    try {
      final loc = widget.storage.getLocation();
      final method = widget.storage.getInt('calc_method', defaultValue: 0);
      final school = widget.storage.getInt('asr_method', defaultValue: 0);

      final PrayerTimeData data = await ApiService.fetchPrayerTimes(
        latitude: loc['latitude'] ?? 30.0444,
        longitude: loc['longitude'] ?? 31.2357,
        method: method,
        school: school,
      );
      await NotificationService().schedulePrayerAlarms(data, widget.storage);
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final isAr = TranslationService.isArabic;

    return Scaffold(
      appBar: AppBar(
        title: Text(isAr ? 'تنبيهات شهر رمضان المبارك' : 'Ramadan Reminders'),
      ),
      body: ListView(
        padding: const EdgeInsets.all(16.0),
        children: [
          Card(
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
            ),
            child: Column(
              children: [
                SwitchListTile(
                  title: Text(
                    isAr ? 'تذكير السحور قبل الفجر' : 'Pre-Fajr Suhoor Reminder',
                  ),
                  subtitle: Text(
                    isAr
                        ? 'تنبيه احتياطي قبل الفجر (يمتد السحور شرعاً حتى أذان الفجر الصادق)'
                        : 'Optional wake/reminder before Fajr (Suhoor remains permissible until true Fajr)',
                  ),
                  value: _imsakEnabled,
                  onChanged: (val) async {
                    setState(() {
                      _imsakEnabled = val;
                    });
                    await widget.storage.setBool('ramadan_imsak_enabled', val);
                    _rescheduleAlarms();
                  },
                ),
                if (_imsakEnabled) ...[
                  const Divider(height: 1),
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16.0,
                      vertical: 8.0,
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          isAr
                              ? 'التذكير قبل الفجر بـ:'
                              : 'Reminder offset before Fajr:',
                        ),
                        DropdownButton<int>(
                          value: [0, 5, 10, 15, 20, 30].contains(_imsakOffset)
                              ? _imsakOffset
                              : 15,
                          items: [0, 5, 10, 15, 20, 30].map((m) {
                            return DropdownMenuItem<int>(
                              value: m,
                              child: Text(
                                m == 0
                                    ? (isAr ? 'عند الفجر (0)' : 'At Fajr (0)')
                                    : '$m ${isAr ? "دقائق" : "mins"}',
                              ),
                            );
                          }).toList(),
                          onChanged: (val) async {
                            if (val != null) {
                              setState(() {
                                _imsakOffset = val;
                              });
                              await widget.storage.setInt(
                                'ramadan_imsak_offset',
                                val,
                              );
                              _rescheduleAlarms();
                            }
                          },
                        ),
                      ],
                    ),
                  ),
                ],
                const Divider(height: 1),
                SwitchListTile(
                  title: Text(isAr ? 'تنبيه الإفطار' : 'Iftar Alert'),
                  subtitle: Text(
                    isAr
                        ? 'تنبيه ودعاء عند دخول وقت المغرب'
                        : 'Alert and Dua at Maghrib time',
                  ),
                  value: _iftarEnabled,
                  onChanged: (val) async {
                    setState(() {
                      _iftarEnabled = val;
                    });
                    await widget.storage.setBool('ramadan_iftar_enabled', val);
                    _rescheduleAlarms();
                  },
                ),
                const Divider(height: 1),
                SwitchListTile(
                  title: Text(isAr ? 'تذكير صلاة التراويح' : 'Taraweeh Reminder'),
                  subtitle: Text(
                    isAr
                        ? 'تنبيه بعد دخول وقت العشاء بـ ١٥ دقيقة'
                        : 'Reminder 15 minutes after Isha in Ramadan',
                  ),
                  value: _taraweehEnabled,
                  onChanged: (val) async {
                    setState(() {
                      _taraweehEnabled = val;
                    });
                    await widget.storage.setBool(
                      'ramadan_taraweeh_enabled',
                      val,
                    );
                    _rescheduleAlarms();
                  },
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
