import 'dart:async';
import 'dart:typed_data';
import 'package:flutter_pcm_sound/flutter_pcm_sound.dart';
import '../../utils/app_logger.dart';
import '../../utils/markdown_helper.dart';
import '../languages/languages.dart';
import 'on_device_tts.dart';
import 'sarvam_streaming_tts_provider.dart';
import 'streaming_tts_provider.dart';
import 'tts_voice_resolver.dart';
import 'tts_warm_connection.dart';

enum TtsPlaybackState { idle, connecting, buffering, playing, paused, stopped, error }

class TtsService {
  static const _sampleRate = 22050;
  static const _channels = 1;

  /// Sarvam's voice is billed per character and was too expensive for the ₹50
  /// monthly allowance, so it is off. Flip to bring it back as a fallback.
  static const allowPaidVoice = false;

  SarvamStreamingTtsProvider? _provider;
  final _warm = TtsWarmConnection();
  // Sarvam bills per character (about ₹0.30 for a 100-character reply), so the
  // phone's own free voice is used whenever it has the language installed.
  final _onDevice = OnDeviceTts();
  bool _speakingOnDevice = false;

  /// Plain-words reason for the last [TtsPlaybackState.error], for the UI.
  String? lastError;
  String? _lastSpeaker;
  StreamSubscription<TtsAudioChunk>? _audioSubscription;
  StreamSubscription<StreamingTtsEventData>? _eventSubscription;

  // Queue of int16 samples waiting to be fed to the player.
  final _sampleQueue = <int>[];
  bool _playerInitialized = false;
  bool _playbackStarted = false;
  bool _ttsCompleted = false;
  Timer? _drainCheckTimer;

  String? _currentText;
  bool _isActive = false;
  bool _isPaused = false;

  final _stateController = StreamController<TtsPlaybackState>.broadcast();

  String? get currentText => _currentText;
  bool get isActive => _isActive;
  bool get isPaused => _isPaused;

  /// Holds the already-buffered audio (the native buffer drains in ~150ms);
  /// [resume] continues from the queue.
  void pause() {
    // The phone's engine can't pause mid-sentence; pausing stops it.
    if (_speakingOnDevice) {
      stop();
      return;
    }
    if (!_isActive || !_playbackStarted || _isPaused) return;
    _isPaused = true;
    _emitState(TtsPlaybackState.paused);
  }

  void resume() {
    if (!_isActive || !_isPaused) return;
    _isPaused = false;
    _emitState(TtsPlaybackState.playing);
    FlutterPcmSound.start();
    _onFeed(0);
  }
  Stream<TtsPlaybackState> get stateChanges => _stateController.stream;

  /// Opens a hot connection (and audio player) so the next [speak] starts
  /// without connect latency. [textHint] (e.g. the user's message) picks the
  /// likely reply language. Safe to call repeatedly; never throws.
  Future<void> prewarm(String speaker, {String textHint = ''}) async {
    _lastSpeaker = speaker;
    final plan = TtsVoicePlan.resolve(textHint, speaker);
    // Opening the paid connection is only useful if the paid voice will be used.
    if (!allowPaidVoice) return;
    await _warm.warm(plan);
    if (!_isActive) {
      try {
        await _initPlayer();
      } catch (_) {}
    }
  }

  /// Callers gate on the `ttsEnabled` setting; this always speaks.
  Future<void> speak(String text, {String speaker = TtsConfig.defaultSpeaker}) async {
    if (text.isEmpty) return;

    await stop();

    final stripped = MarkdownHelper.stripMarkdown(text);
    if (stripped.trim().isEmpty) return;

    _currentText = text;
    _isActive = true;
    _isPaused = false;
    _ttsCompleted = false;
    _playbackStarted = false;
    _emitState(TtsPlaybackState.connecting);

    try {
      final plan = TtsVoicePlan.resolve(stripped, speaker);
      _lastSpeaker = speaker;
      if (await _speakOnDevice(stripped, plan.languageCode)) return;
      if (!allowPaidVoice) {
        AppLogger.warning('TtsService: no on-device voice for ${plan.languageCode}; paid voice is off');
        final name = LanguageRegistry.byCode(plan.languageCode)?.englishName ?? plan.languageCode;
        lastError = 'This phone has no $name voice. To add one: Settings > '
            'search "Text-to-speech" > tap the gear next to Google > '
            'Install voice data > $name.';
        _isActive = false;
        _currentText = null;
        _emitState(TtsPlaybackState.error);
        return;
      }

      await _initPlayer();
      final warm = await _warm.take(plan);
      if (warm != null) {
        _provider = warm;
      } else {
        _provider = SarvamStreamingTtsProvider();
      }
      _audioSubscription = _provider!.audioChunks.listen(_onAudioChunk);
      _eventSubscription = _provider!.events.listen(_onEvent);

      if (warm == null) {
        final config = plan.toConfig();
        await _provider!.connect(config: config);
        _provider!.sendConfig(config);
      }

      _emitState(TtsPlaybackState.buffering);

      _provider!.sendText(stripped);
      _provider!.sendFlush();
    } catch (e) {
      AppLogger.error('TtsService: failed to start', e);
      lastError = "Couldn't play the voice. Please try again.";
      _emitState(TtsPlaybackState.error);
      await _cleanup();
    }
  }

  /// Free path. The engine's own answer decides: `isLanguageInstalled` is
  /// unreliable for voices Google downloads on demand, so there is no
  /// pre-check, only whether [OnDeviceTts.speak] is accepted.
  Future<bool> _speakOnDevice(String text, String languageCode) async {
    _onDevice.onDone = () {
      if (!_speakingOnDevice) return;
      _speakingOnDevice = false;
      _isActive = false;
      _isPaused = false;
      _currentText = null;
      _emitState(TtsPlaybackState.idle);
    };
    _speakingOnDevice = true;
    if (!await _onDevice.speak(text, languageCode)) {
      _speakingOnDevice = false;
      return false;
    }
    _emitState(TtsPlaybackState.playing);
    return true;
  }

  Future<void> _initPlayer() async {
    if (_playerInitialized) return;
    await FlutterPcmSound.setup(
      sampleRate: _sampleRate,
      channelCount: _channels,
    );
    // Feed callback fires when remaining frames drop below this threshold.
    // ~150ms cushion at 22050 Hz mono.
    await FlutterPcmSound.setFeedThreshold(_sampleRate ~/ 7);
    FlutterPcmSound.setFeedCallback(_onFeed);
    _playerInitialized = true;
  }

  Future<void> stop() async {
    if (_speakingOnDevice) {
      _speakingOnDevice = false;
      await _onDevice.stop();
    }
    if (!_isActive && !_playbackStarted) return;
    _isActive = false;
    _isPaused = false;
    _currentText = null;
    _emitState(TtsPlaybackState.stopped);
    await _cleanup();
  }

  Future<void> _cleanup() async {
    _drainCheckTimer?.cancel();
    _drainCheckTimer = null;

    await _audioSubscription?.cancel();
    _audioSubscription = null;
    await _eventSubscription?.cancel();
    _eventSubscription = null;

    if (_provider?.isConnected == true) {
      await _provider?.close();
    }
    _provider = null;

    _sampleQueue.clear();
    _playbackStarted = false;
    _ttsCompleted = false;

    if (_playerInitialized) {
      try {
        await FlutterPcmSound.release();
      } catch (_) {}
      _playerInitialized = false;
    }
  }

  void _onAudioChunk(TtsAudioChunk chunk) {
    if (!_isActive) return;
    // Sarvam PCM = signed 16-bit little-endian samples.
    final samples = Int16List.view(
      chunk.audioBytes.buffer,
      chunk.audioBytes.offsetInBytes,
      chunk.audioBytes.lengthInBytes ~/ 2,
    );
    _sampleQueue.addAll(samples);

    if (!_playbackStarted) {
      _playbackStarted = true;
      _emitState(TtsPlaybackState.playing);
      FlutterPcmSound.start();
      // Kick the first feed manually since threshold may not be crossed yet.
      _onFeed(0);
    }
  }

  void _onFeed(int remainingFrames) {
    if (!_isActive || _isPaused) return;
    if (_sampleQueue.isEmpty) {
      // If TTS is done and queue is drained, schedule end-of-playback check.
      if (_ttsCompleted) _scheduleDrainCheck(remainingFrames);
      return;
    }
    final take = _sampleQueue.length < 8192 ? _sampleQueue.length : 8192;
    final chunk = _sampleQueue.sublist(0, take);
    _sampleQueue.removeRange(0, take);
    FlutterPcmSound.feed(PcmArrayInt16.fromList(chunk));
  }

  void _scheduleDrainCheck(int remainingFrames) {
    if (_drainCheckTimer != null) return;
    // Wait for the player's buffered samples to drain before declaring done.
    final ms = (remainingFrames / _sampleRate * 1000).ceil() + 100;
    _drainCheckTimer = Timer(Duration(milliseconds: ms), () {
      _drainCheckTimer = null;
      if (_isActive && _ttsCompleted && _sampleQueue.isEmpty) {
        _isActive = false;
        _currentText = null;
        _emitState(TtsPlaybackState.idle);
        _cleanup().then((_) {
          // Make the next play instant too.
          final s = _lastSpeaker;
          if (s != null) prewarm(s);
        });
      }
    });
  }

  void _onEvent(StreamingTtsEventData event) {
    switch (event.event) {
      case StreamingTtsEvent.completed:
        _ttsCompleted = true;
        // If no audio ever arrived, finish immediately.
        if (!_playbackStarted) {
          _isActive = false;
          _currentText = null;
          _emitState(TtsPlaybackState.idle);
          _cleanup();
        }
      case StreamingTtsEvent.error:
        AppLogger.error('TtsService: provider error: ${event.message}');
        lastError = "Couldn't play the voice. Check your internet and try again.";
        _emitState(TtsPlaybackState.error);
        _cleanup();
      case StreamingTtsEvent.disconnected:
        // Server may close idle connections after playback — only a problem
        // if it happens mid-TTS before completion.
        if (_isActive && !_ttsCompleted) {
          _ttsCompleted = true;
        }
      case StreamingTtsEvent.connected:
        break;
    }
  }

  void _emitState(TtsPlaybackState state) {
    if (!_stateController.isClosed) {
      _stateController.add(state);
    }
  }

  Future<void> dispose() async {
    await stop();
    await _warm.close();
    await _stateController.close();
  }
}
