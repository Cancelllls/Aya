import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:audioplayers/audioplayers.dart';
import '../models/quran_models.dart';
import '../services/api_service.dart';
import '../services/audio_manager.dart';
import '../services/reciters_cache_service.dart';
import '../services/translation_service.dart';

class QiraatScreen extends StatefulWidget {
  const QiraatScreen({super.key});
  @override
  State<QiraatScreen> createState() => _QiraatScreenState();
}

class _QiraatScreenState extends State<QiraatScreen> {
  bool _isLoadingRiwayat = true;
  String? _errorMessage;
  List<dynamic> _riwayat = [];
  Map<String, dynamic>? _selectedRiwayah;

  bool _isLoadingReciters = false;
  List<dynamic> _reciters = [];
  Map<String, dynamic>? _selectedReciter;

  final AudioPlayer _audioPlayer = AudioPlayer();
  bool _isPlaying = false;
  int? _playingSurah;
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;

  List<Surah> _surahs = [];

  @override
  void initState() {
    super.initState();
    _fetchRiwayat();
    _loadSurahs();
    _audioPlayer.onPlayerStateChanged.listen((state) {
      if (mounted) setState(() => _isPlaying = state == PlayerState.playing);
    });
    _audioPlayer.onPositionChanged.listen((pos) {
      if (mounted) setState(() => _position = pos);
    });
    _audioPlayer.onDurationChanged.listen((dur) {
      if (mounted) setState(() => _duration = dur);
    });
    _audioPlayer.onPlayerComplete.listen((_) {
      if (mounted) {
        setState(() {
          _isPlaying = false;
          _playingSurah = null;
          _position = Duration.zero;
        });
      }
    });
  }

  Future<void> _loadSurahs() async {
    final surahs = await ApiService.fetchSurahList();
    if (mounted) setState(() => _surahs = surahs);
  }

  Future<void> _fetchRiwayat() async {
    if (mounted) {
      setState(() {
        _isLoadingRiwayat = true;
        _errorMessage = null;
      });
    }
    try {
      final lang = TranslationService.isArabic ? 'ar' : 'en';
      final res = await http
          .get(Uri.parse('https://mp3quran.net/api/v3/riwayat?language=$lang'))
          .timeout(const Duration(seconds: 10));
      if (res.statusCode == 200) {
        final data = json.decode(utf8.decode(res.bodyBytes));
        if (mounted) {
          setState(() {
            _riwayat = List<dynamic>.from(data['riwayat'] ?? []);
            _isLoadingRiwayat = false;
          });
          return;
        }
      }
    } catch (_) {}

    // Offline / failure fallback from cached reciters or report error cleanly.
    if (mounted) {
      setState(() {
        _isLoadingRiwayat = false;
        _errorMessage = TranslationService.isArabic
            ? 'تعذر تحميل القراءات. تحقق من الاتصال بالإنترنت وأعد المحاولة.'
            : 'Unable to load Qira\'at. Check your internet connection and retry.';
      });
    }
  }

  Future<void> _fetchReciters(int riwayahId) async {
    setState(() {
      _isLoadingReciters = true;
      _errorMessage = null;
      _reciters = [];
      _selectedReciter = null;
      _stopAudio();
    });
    try {
      final lang = TranslationService.isArabic ? 'ar' : 'en';
      final res = await http
          .get(
            Uri.parse(
              'https://mp3quran.net/api/v3/reciters?language=$lang&rewaya=$riwayahId',
            ),
          )
          .timeout(const Duration(seconds: 10));
      if (res.statusCode == 200) {
        final data = json.decode(utf8.decode(res.bodyBytes));
        final rawReciters = List<dynamic>.from(data['reciters'] ?? []);
        rawReciters.sort((a, b) =>
            ((a['name'] as String?) ?? '').compareTo((b['name'] as String?) ?? ''));
        if (mounted) {
          setState(() {
            _reciters = rawReciters;
            _isLoadingReciters = false;
          });
        }
        return;
      }
    } catch (_) {}

    // Offline fallback using RecitersCacheService disk cache
    try {
      final cached = await RecitersCacheService.getRecitersForRiwayah(riwayahId);
      if (mounted) {
        setState(() {
          _reciters = cached;
          _isLoadingReciters = false;
          if (cached.isEmpty) {
            _errorMessage = TranslationService.isArabic
                ? 'لا يوجد قراء متاحون دون إنترنت لهذه الرواية.'
                : 'No cached reciters available offline for this Qira\'ah.';
          }
        });
      }
    } catch (_) {
      if (mounted) setState(() => _isLoadingReciters = false);
    }
  }

  Map<String, dynamic>? _resolveMatchingMoshaf() {
    if (_selectedReciter == null) return null;
    final moshaf = (_selectedReciter!['moshaf'] as List?) ?? [];
    if (moshaf.isEmpty) return null;
    final currentRiwayahId = _selectedRiwayah?['id'];
    return Map<String, dynamic>.from(
      moshaf.firstWhere(
        (m) => currentRiwayahId != null && m['rewaya_id'] == currentRiwayahId,
        orElse: () => moshaf.first,
      ),
    );
  }

  List<Surah> _filteredSurahsForReciter() {
    final m = _resolveMatchingMoshaf();
    final surahListRaw = m?['surah_list']?.toString().trim() ?? '';
    if (surahListRaw.isEmpty) return _surahs;
    final allowed = surahListRaw
        .split(',')
        .map((s) => int.tryParse(s.trim()))
        .whereType<int>()
        .toSet();
    if (allowed.isEmpty) return _surahs;
    return _surahs.where((s) => allowed.contains(s.number)).toList();
  }

  Future<void> _playSurah(int surahNumber) async {
    final matchingMoshaf = _resolveMatchingMoshaf();
    if (matchingMoshaf == null) return;
    final server = (matchingMoshaf['server'] as String?) ?? '';
    if (server.isEmpty) return;
    final formattedNumber = surahNumber.toString().padLeft(3, '0');
    final url = server.endsWith('/')
        ? '$server$formattedNumber.mp3'
        : '$server/$formattedNumber.mp3';

    AudioManager.instance.stop();
    try {
      await _audioPlayer.stop();
      await _audioPlayer.play(UrlSource(url));
      if (mounted) setState(() => _playingSurah = surahNumber);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              TranslationService.isArabic
                  ? 'تعذر تشغيل التلاوة. تحقق من الاتصال بالإنترنت.'
                  : 'Unable to play recitation. Check your internet connection.',
            ),
          ),
        );
      }
    }
  }

  Future<void> _stopAudio() async {
    await _audioPlayer.stop();
    setState(() => _playingSurah = null);
  }

  @override
  void dispose() {
    _audioPlayer.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: Text(
          TranslationService.isArabic
              ? "تلاوات القراءات"
              : "Qira'at Recitations",
        ),
        backgroundColor: Colors.transparent,
        elevation: 0,
      ),
      body: Column(
        children: [
          if (_isLoadingRiwayat)
            const Padding(
              padding: EdgeInsets.all(20),
              child: CircularProgressIndicator(color: Color(0xFFE5C158)),
            )
          else if (_riwayat.isNotEmpty)
            Padding(
              padding: const EdgeInsets.all(16),
              child: DropdownButtonFormField<Map<String, dynamic>>(
                decoration: InputDecoration(
                  labelText: TranslationService.isArabic
                      ? "اختر الرواية"
                      : "Select Qira'ah",
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                  filled: true,
                  fillColor: theme.cardColor,
                ),
                value: _selectedRiwayah,
                items: _riwayat.map((r) {
                  return DropdownMenuItem<Map<String, dynamic>>(
                    value: r,
                    child: Text(r['name']),
                  );
                }).toList(),
                onChanged: (val) {
                  if (val != null) {
                    setState(() => _selectedRiwayah = val);
                    _fetchReciters(val['id']);
                  }
                },
              ),
            ),

          if (_isLoadingReciters)
            const Padding(
              padding: EdgeInsets.all(20),
              child: CircularProgressIndicator(color: Color(0xFFE5C158)),
            )
          else if (_reciters.isNotEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: DropdownButtonFormField<Map<String, dynamic>>(
                decoration: InputDecoration(
                  labelText: TranslationService.isArabic
                      ? "اختر القارئ"
                      : "Select Reciter",
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                  filled: true,
                  fillColor: theme.cardColor,
                ),
                value: _selectedReciter,
                items: _reciters.map((r) {
                  return DropdownMenuItem<Map<String, dynamic>>(
                    value: r,
                    child: Text(r['name']),
                  );
                }).toList(),
                onChanged: (val) {
                  setState(() {
                    _selectedReciter = val;
                    _stopAudio();
                  });
                },
              ),
            ),

          const SizedBox(height: 16),
          if (_errorMessage != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      _errorMessage!,
                      style: const TextStyle(color: Colors.redAccent, fontSize: 13),
                    ),
                  ),
                  TextButton.icon(
                    onPressed: _selectedRiwayah != null
                        ? () => _fetchReciters(_selectedRiwayah!['id'])
                        : _fetchRiwayat,
                    icon: const Icon(Icons.refresh, color: Color(0xFFE5C158), size: 18),
                    label: Text(
                      TranslationService.isArabic ? 'إعادة' : 'Retry',
                      style: const TextStyle(color: Color(0xFFE5C158)),
                    ),
                  ),
                ],
              ),
            ),
          Expanded(
            child: _selectedReciter == null
                ? Center(
                    child: Text(
                      TranslationService.isArabic
                          ? "يرجى اختيار الرواية والقارئ"
                          : "Please select Qira'ah and Reciter",
                    ),
                  )
                : Builder(
                    builder: (context) {
                      final visibleSurahs = _filteredSurahsForReciter();
                      return ListView.builder(
                        itemCount: visibleSurahs.length,
                        itemBuilder: (context, index) {
                          final surah = visibleSurahs[index];
                          final isPlaying =
                              _playingSurah == surah.number && _isPlaying;
                          return ListTile(
                            leading: CircleAvatar(
                              backgroundColor: isPlaying
                                  ? const Color(0xFFE5C158)
                                  : theme.cardColor,
                              child: Text(
                                '${surah.number}',
                                style: TextStyle(
                                  color: isPlaying ? Colors.black : null,
                                ),
                              ),
                            ),
                            title: Text(
                              TranslationService.isArabic
                                  ? surah.name
                                  : surah.englishName,
                            ),
                            trailing: IconButton(
                              icon: Icon(
                                isPlaying
                                    ? Icons.stop_circle
                                    : Icons.play_circle_fill,
                                color: const Color(0xFFE5C158),
                              ),
                              onPressed: () {
                                if (isPlaying) {
                                  _stopAudio();
                                } else {
                                  _playSurah(surah.number);
                                }
                              },
                            ),
                          );
                        },
                      );
                    },
                  ),
          ),

          if (_playingSurah != null)
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: theme.cardColor,
                boxShadow: const [
                  BoxShadow(
                    color: Colors.black12,
                    blurRadius: 10,
                    offset: Offset(0, -5),
                  ),
                ],
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    TranslationService.isArabic
                        ? "جاري التشغيل: سورة ${_surahs.firstWhere((s) => s.number == _playingSurah).name}"
                        : "Playing: ${_surahs.firstWhere((s) => s.number == _playingSurah).englishName}",
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                  Builder(
                    builder: (context) {
                      final maxSec = _duration.inSeconds > 0
                          ? _duration.inSeconds.toDouble()
                          : 1.0;
                      final valSec = _position.inSeconds
                          .toDouble()
                          .clamp(0.0, maxSec);
                      return Slider(
                        activeColor: const Color(0xFFE5C158),
                        value: valSec,
                        max: maxSec,
                        onChanged: (val) {
                          _audioPlayer.seek(Duration(seconds: val.toInt()));
                        },
                      );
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
