import 'dart:async';
import '../../utils/app_logger.dart';
import 'sarvam_streaming_tts_provider.dart';
import 'streaming_tts_provider.dart';
import 'tts_voice_resolver.dart';

/// A pre-opened, pre-configured Sarvam TTS WebSocket so the next utterance can
/// start without paying the connect + config round trips. Single use: [take]
/// hands the provider over to the caller, which closes it after playback.
///
/// Billing is per character at the wallet worker, so an idle socket is free.
/// A ping keeps it open and it is dropped after [_maxIdle] to avoid leaving
/// sockets lying around.
class TtsWarmConnection {
  static const _pingEvery = Duration(seconds: 20);
  static const _maxIdle = Duration(seconds: 90);

  SarvamStreamingTtsProvider? _provider;
  String? _key;
  Future<void>? _opening;
  StreamSubscription<StreamingTtsEventData>? _eventSub;
  Timer? _pingTimer;
  Timer? _idleTimer;

  bool get isWarm => _provider?.isConnected == true;

  /// Opens (or keeps) a warm connection for [plan]. Never throws.
  Future<void> warm(TtsVoicePlan plan) {
    final key = plan.key;
    if (isWarm && _key == key) {
      _restartIdleTimer();
      return Future.value();
    }
    if (_opening != null && _key == key) return _opening!;
    _opening = _open(plan).whenComplete(() => _opening = null);
    return _opening!;
  }

  Future<void> _open(TtsVoicePlan plan) async {
    await close();
    final provider = SarvamStreamingTtsProvider();
    _key = plan.key;
    try {
      final config = plan.toConfig();
      await provider.connect(config: config);
      provider.sendConfig(config);
      _provider = provider;
      _eventSub = provider.events.listen((e) {
        if (e.event == StreamingTtsEvent.error ||
            e.event == StreamingTtsEvent.disconnected) {
          close();
        }
      });
      _pingTimer = Timer.periodic(_pingEvery, (_) => provider.sendPing());
      _restartIdleTimer();
      AppLogger.info('TtsWarmConnection: ready (${plan.key})');
    } catch (e) {
      AppLogger.error('TtsWarmConnection: warm-up failed', e);
      _key = null;
      await provider.close();
    }
  }

  void _restartIdleTimer() {
    _idleTimer?.cancel();
    _idleTimer = Timer(_maxIdle, () {
      AppLogger.info('TtsWarmConnection: idle timeout, closing');
      close();
    });
  }

  /// Returns the warm provider for [plan] (waiting for an in-flight
  /// warm-up), or null if none is usable. The caller owns it afterwards.
  Future<SarvamStreamingTtsProvider?> take(TtsVoicePlan plan) async {
    if (_opening != null && _key == plan.key) await _opening;
    if (!isWarm || _key != plan.key) return null;
    final provider = _provider;
    _release();
    return provider;
  }

  void _release() {
    _pingTimer?.cancel();
    _pingTimer = null;
    _idleTimer?.cancel();
    _idleTimer = null;
    _eventSub?.cancel();
    _eventSub = null;
    _provider = null;
    _key = null;
  }

  Future<void> close() async {
    final provider = _provider;
    _release();
    await provider?.close();
  }
}
