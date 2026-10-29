import 'package:flutter_tts/flutter_tts.dart';
import '../../utils/app_logger.dart';

/// What the phone's own speech engine can do for one language code.
enum OnDeviceVoiceStatus {
  /// Voice data is on the device; speaking is free and works offline.
  installed,

  /// The engine knows the language but the voice data isn't downloaded.
  notInstalled,

  /// The engine doesn't support the language at all.
  unsupported,
}

/// Thin wrapper over the Android/iOS built-in text-to-speech engine. Free and
/// offline, so it is the candidate for the "cheap" tier next to Sarvam. Never
/// throws: failures come back as [OnDeviceVoiceStatus.unsupported] / `false`.
class OnDeviceTts {
  final FlutterTts _tts = FlutterTts();

  /// Called when the engine finishes, is stopped, or fails; set before [speak].
  void Function()? onDone;

  OnDeviceTts() {
    _tts.setCompletionHandler(() => onDone?.call());
    _tts.setCancelHandler(() => onDone?.call());
    _tts.setErrorHandler((_) => onDone?.call());
  }

  Future<OnDeviceVoiceStatus> status(String languageCode) async {
    try {
      final available = await _tts.isLanguageAvailable(languageCode);
      if (available != true) return OnDeviceVoiceStatus.unsupported;
      final installed = await _tts.isLanguageInstalled(languageCode);
      return installed == true
          ? OnDeviceVoiceStatus.installed
          : OnDeviceVoiceStatus.notInstalled;
    } catch (e) {
      AppLogger.warning('OnDeviceTts: status($languageCode) failed: $e');
      return OnDeviceVoiceStatus.unsupported;
    }
  }

  /// Speaks [text] in [languageCode]. Returns false if the engine refused.
  Future<bool> speak(String text, String languageCode) async {
    try {
      await _tts.stop();
      final set = await _tts.setLanguage(languageCode);
      if (set != 1) {
        AppLogger.warning('OnDeviceTts: setLanguage($languageCode) returned $set');
        return false;
      }
      final result = await _tts.speak(text);
      return result == 1;
    } catch (e) {
      AppLogger.warning('OnDeviceTts: speak failed: $e');
      return false;
    }
  }

  Future<void> stop() async {
    try {
      await _tts.stop();
    } catch (_) {}
  }

  /// Engine package names (e.g. com.google.android.tts), for diagnostics.
  Future<List<String>> engines() async {
    try {
      final list = await _tts.getEngines;
      return [for (final e in list as List) e.toString()];
    } catch (_) {
      return const [];
    }
  }
}
