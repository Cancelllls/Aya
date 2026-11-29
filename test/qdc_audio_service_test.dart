import 'dart:convert';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:aya_app/services/qdc_audio_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('QdcAudioService', () {
    test('getQdcReciterId returns valid integer IDs for supported reciters', () {
      expect(QdcAudioService.getQdcReciterId('ar.alafasy'), equals(7));
      expect(QdcAudioService.getQdcReciterId('ar.abdulbasitmurattal'), equals(2));
      expect(QdcAudioService.getQdcReciterId('ar.abdulbasitmujawwad'), equals(1));
      expect(QdcAudioService.getQdcReciterId('ar.sudais'), equals(3));
      expect(QdcAudioService.getQdcReciterId('ar.shatri'), equals(4));
      expect(QdcAudioService.getQdcReciterId('ar.rifai'), equals(5));
      expect(QdcAudioService.getQdcReciterId('ar.husary'), equals(6));
      expect(QdcAudioService.getQdcReciterId('ar.husarymuallim'), equals(12));
      expect(QdcAudioService.getQdcReciterId('ar.minshawi'), equals(9));
      expect(QdcAudioService.getQdcReciterId('ar.saoodshuraym'), equals(10));
      expect(QdcAudioService.getQdcReciterId('ar.alqasim'), equals(11));
      expect(QdcAudioService.getQdcReciterId('ar.muhammadayyoub'), isNull);
    });

    test('getQdcReciterId returns null for unknown reciters', () {
      expect(QdcAudioService.getQdcReciterId('unknown.reciter'), isNull);
    });

    test('getCanonicalReciterId resolves legacy aliases to canonical IDs', () {
      expect(
        QdcAudioService.getCanonicalReciterId('ar.abdurrahmaansudais'),
        equals('ar.sudais'),
      );
      expect(
        QdcAudioService.getCanonicalReciterId('ar.abdulsamad'),
        equals('ar.abdulbasitmurattal'),
      );
      expect(
        QdcAudioService.getCanonicalReciterId('ar.shaatree'),
        equals('ar.shatri'),
      );
      expect(
        QdcAudioService.getCanonicalReciterId('ar.hanirifai'),
        equals('ar.rifai'),
      );
      expect(
        QdcAudioService.getCanonicalReciterId('ar.muhammadayyoub'),
        equals('ar.muhammadayyoub'),
      );
    });

    test('bundled timestamp assets are declared in pubspec and match reciter URLs', () async {
      final alafasy = jsonDecode(
        await rootBundle.loadString('assets/timestamps/ar.alafasy/1.json'),
      ) as Map<String, dynamic>;
      expect(alafasy['audio_url'], contains('mishari_al_afasy'));

      final shuraim = jsonDecode(
        await rootBundle.loadString('assets/timestamps/ar.saoodshuraym/1.json'),
      ) as Map<String, dynamic>;
      expect(shuraim['audio_url'], contains('saud_ash-shuraym'));

      final minshawiMuj = jsonDecode(
        await rootBundle.loadString('assets/timestamps/ar.minshawimujawwad/1.json'),
      ) as Map<String, dynamic>;
      expect(minshawiMuj['audio_url'], contains('quran/minshawi_mujawwad/001.mp3'));
    });

    test('getCanonicalReciterId preserves already-canonical IDs unchanged', () {
      expect(
        QdcAudioService.getCanonicalReciterId('ar.alafasy'),
        equals('ar.alafasy'),
      );
      expect(
        QdcAudioService.getCanonicalReciterId('ar.husary'),
        equals('ar.husary'),
      );
    });
  });
}
