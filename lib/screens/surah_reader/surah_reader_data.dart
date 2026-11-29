part of 'surah_reader_screen.dart';

extension SurahReaderData on _SurahReaderScreenState {
  Future<void> _fetchDynamicReciters(
    String scriptType, {
    StateSetter? modalSetState,
  }) async {
    if (scriptType == 'hafs') {
      if (mounted) {
        updateState(() {
          _dynamicReciters = [];
        });
      }
      if (modalSetState != null) modalSetState(() {});
      return;
    }

    // Map script type to mp3quran riwayah id
    int riwayahId = 1;
    switch (scriptType) {
      case 'warsh':
        riwayahId = 2;
        break;
      case 'qaloon':
        riwayahId = 5;
        break;
      case 'shuba':
        riwayahId = 15;
        break;
      case 'duri':
        riwayahId = 13;
        break;
      case 'susi':
        riwayahId = 7;
        break;
      case 'bazzi':
        riwayahId = 4;
        break;
      case 'qunbul':
        riwayahId = 6;
        break;
    }

    if (mounted) {
      updateState(() => _isLoadingReciters = true);
      if (modalSetState != null) modalSetState(() {});
    }
    try {
      final filteredReciters = await RecitersCacheService.getRecitersForRiwayah(
        riwayahId,
      );

      if (mounted) {
        updateState(() {
          _dynamicReciters = filteredReciters;
          _dynamicReciters.sort(
            (a, b) => (a['name'] as String).compareTo(b['name'] as String),
          );
          _isLoadingReciters = false;

          // Set first dynamic reciter as default if none selected or if current is invalid
          final currentReciter =
              widget.storage.getString('default_reciter');
          if (!currentReciter.startsWith('mp3quran_server_') &&
              _dynamicReciters.isNotEmpty) {
            final moshaf = _dynamicReciters[0]['moshaf'] as List;
            if (moshaf.isNotEmpty) {
              final server = moshaf[0]['server'] as String;
              widget.storage.setString(
                'default_reciter',
                'mp3quran_server_$server',
              );
            }
          }
        });
        if (modalSetState != null) modalSetState(() {});
      }
    } catch (e) {
      if (mounted) {
        updateState(() => _isLoadingReciters = false);
        if (modalSetState != null) modalSetState(() {});
      }
    }
  }

  Future<void> _loadAllSurahs() async {
    try {
      final list = await ApiService.fetchSurahList();
      updateState(() {
        _allSurahs = list;
      });
    } catch (_) {}
  }

  Future<void> _ensureTafsirLoaded() async {
    if (_tafsirLoaded) return;
    final hasContent = _ayahList.any((a) => a.tafseer.isNotEmpty);
    if (hasContent) return;

    try {
      final tafsirEdition = widget.storage.getString(
        'default_tafsir',
        defaultValue: 'ar.muyassar',
      );
      await ApiService.fetchTafsirForSurah(
        _currentSurah.number,
        _ayahList,
        tafsirEdition: tafsirEdition,
      );
    } catch (_) {}
    _tafsirLoaded = true;
    updateState(() {});
  }

  Future<void> _loadAyahs() async {
    updateState(() {
      _isLoading = true;
      _tafsirLoaded = false;
    });
    try {
      final tafsirEdition = widget.storage.getString(
        'default_tafsir',
        defaultValue: 'ar.muyassar',
      );
      final translationEdition = widget.translationEdition ??
          widget.storage.getString(
            'default_translation',
            defaultValue: 'en.sahih',
          );
      _translationEdition = translationEdition;

      List<Ayah> list;
      if (_quranScriptType == 'hafs') {
        list = await ApiService.fetchSurahDetails(
          _currentSurah.number,
          tafsirEdition: tafsirEdition,
          translationEdition: translationEdition,
        );
      } else {
        list = await LocalQuranService.getSurahAyahs(
          _currentSurah.number,
          _quranScriptType,
        );
        final dbList = await ApiService.fetchSurahDetails(
          _currentSurah.number,
          tafsirEdition: tafsirEdition,
          translationEdition: translationEdition,
        );
        _alignTranslationsFromHafs(list, dbList, _currentSurah.number);
      }
      updateState(() {
        _ayahList = list;
        _isLoading = false;
      });
      // Compute hizb/juz range once after load (fix #5).
      _computeHizbRangeText();
      // Discard recognizers from the previous surah so they are rebuilt
      // fresh for new ayahs. Within a surah, itemBuilder reuses them (fix #1).
      for (var recs in _pageRecognizers.values) {
        for (var r in recs) { r.dispose(); }
      }
      _pageRecognizers.clear();
      _pageKeys.clear();
      _ayahKeys.clear();

      if (widget.initialAyahNumber != null && widget.initialAyahNumber! > 0) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          _scrollToAyah(widget.initialAyahNumber!);
        });
      } else if (!widget.isInsidePager) {
        final lastAyahInSurah = widget.storage.getLastReadAyahForSurah(
          _currentSurah.number,
        );
        if (lastAyahInSurah != null && lastAyahInSurah > 2) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            _scrollToAyah(lastAyahInSurah);
          });
        }
      }
      // If user is already in tafsir mode, lazy-load it now
      if (_readingMode == 'tafseer') {
        unawaited(_ensureTafsirLoaded());
      }
    } catch (e) {
      if (mounted) {
        updateState(() => _isLoading = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('${TranslationService.t('failed_load_verses')}: $e'),
          ),
        );
      }
    }
  }

  /// Normalizes Arabic consonantal skeleton for cross-Riwayah verse alignment.
  static String _normConsonants(String s) {
    return s
        .replaceAll(RegExp(r'[\u064B-\u065F\u0670\u06D6-\u06ED\u0640\ufeff]'), '')
        .replaceAll(RegExp(r'[أإآٱؤئء]'), 'ا')
        .replaceAll('ة', 'ه')
        .replaceAll('ى', 'ي')
        .replaceAll(RegExp(r'[^ا-ي]'), '');
  }

  /// Aligns Hafs translations and tafsirs onto Qira'ah verses even where verse numbering differs (e.g. Warsh).
  static void _alignTranslationsFromHafs(
    List<Ayah> targetList,
    List<Ayah> hafsList,
    int surahNumber,
  ) {
    if (targetList.isEmpty || hafsList.isEmpty) return;
    if (targetList.length == hafsList.length) {
      for (int i = 0; i < targetList.length; i++) {
        targetList[i].translation = hafsList[i].translation;
        targetList[i].tafseer = hafsList[i].tafseer;
      }
      return;
    }

    // In Warsh Al-Fatihah, Ayah 1 begins with Al-Hamd (Hafs 1:2), because Basmalah is unnumbered.
    final workingHafs = (surahNumber == 1 &&
            hafsList.length > 1 &&
            !Ayah.startsWithBasmalah(targetList.first.text))
        ? hafsList.sublist(1)
        : hafsList;

    final hNorms = workingHafs.map((h) => _normConsonants(h.text)).toList();
    final fullHafs = hNorms.join();
    if (fullHafs.isEmpty) return;

    final hRanges = <(int, int)>[];
    int pos = 0;
    for (final hn in hNorms) {
      hRanges.add((pos, pos + hn.length));
      pos += hn.length;
    }

    final tNorms = targetList.map((t) => _normConsonants(t.text)).toList();
    final tTotal = tNorms.fold<int>(0, (sum, s) => sum + (s.isEmpty ? 1 : s.length));
    int tPos = 0;
    int searchFloor = 0;

    for (int i = 0; i < targetList.length; i++) {
      final wt = tNorms[i];
      final keyLen = wt.length < 12 ? wt.length : 12;
      final approx = ((tPos / (tTotal == 0 ? 1 : tTotal)) * fullHafs.length).round();
      final startSearch = (approx - 80).clamp(searchFloor, fullHafs.length);

      int idx = keyLen >= 4
          ? fullHafs.indexOf(wt.substring(0, keyLen), startSearch)
          : -1;
      if (idx == -1 && wt.length >= 6) {
        idx = fullHafs.indexOf(wt.substring(0, 6), startSearch);
      }
      if (idx == -1) {
        idx = approx.clamp(0, fullHafs.length - 1);
      }
      searchFloor = idx;
      final endIdx = (idx + wt.length).clamp(idx + 1, fullHafs.length);

      final minOverlap = wt.length > 12 ? 4 : 1;
      final matchedIndices = <int>[];
      for (int k = 0; k < hRanges.length; k++) {
        final (hStart, hEnd) = hRanges[k];
        final overlap = (endIdx < hEnd ? endIdx : hEnd) - (idx > hStart ? idx : hStart);
        if (overlap > minOverlap) {
          matchedIndices.add(k);
        }
      }
      if (matchedIndices.isEmpty) {
        for (int k = 0; k < hRanges.length; k++) {
          if (idx >= hRanges[k].$1 && idx < hRanges[k].$2) {
            matchedIndices.add(k);
            break;
          }
        }
      }
      if (matchedIndices.isEmpty) {
        matchedIndices.add(hRanges.length - 1);
      }

      final transParts = <String>[];
      final tafsirParts = <String>[];
      for (final k in matchedIndices) {
        final tr = workingHafs[k].translation.trim();
        if (tr.isNotEmpty && !transParts.contains(tr)) transParts.add(tr);
        final tf = workingHafs[k].tafseer.trim();
        if (tf.isNotEmpty && !tafsirParts.contains(tf)) tafsirParts.add(tf);
      }
      targetList[i].translation = transParts.join(' ');
      targetList[i].tafseer = tafsirParts.join('\n\n');
      tPos += wt.isEmpty ? 1 : wt.length;
    }
  }
}
