import 'dart:async';
import 'dart:typed_data';
import '../../utils/app_logger.dart';
import 'audio/audio_front_end.dart';
import 'sarvam_streaming_stt_provider.dart';
import 'streaming_recording_service.dart';
import 'streaming_stt_provider.dart';

class StreamingTranscriptionService {
  // 300ms @ 16kHz, 16-bit mono = 9600 bytes. Used to warm up the server-side
  // recognizer on connect so the first real syllable doesn't get clipped.
  static const int _warmupSilenceBytes = 9600;

  /// How long the socket may take to open. Past this the connection is treated
  /// as failed (error event) instead of leaving the user speaking into a void.
  static const Duration _connectTimeout = Duration(seconds: 15);

  /// After the final flush: wait this long when no speech was detected, and up
  /// to [_maxFinalWait] when there was, since a late-opening socket has to
  /// transcribe everything that was queued while it connected.
  static const Duration _quietFinalWait = Duration(milliseconds: 1500);
  static const Duration _maxFinalWait = Duration(seconds: 10);
  static const Duration _settleAfterLastText = Duration(milliseconds: 700);
  DateTime? _lastFinalTextAt;

  /// Most audio queued while connecting: 30s of 16 kHz 16-bit mono. The local
  /// backup recording keeps everything regardless; this only bounds memory.
  static const int _maxPendingBytes = 16000 * 2 * 30;

  /// Cleanup applied to the audio on its way to speech recognition (not to the
  /// local backup, which stays raw). Tests may replace it.
  static AudioFrontEndConfig frontEndConfig = const AudioFrontEndConfig();

  /// Optional hook for every real-mic chunk before it goes to the STT
  /// provider. Used by the controller to write a fail-safe local recording.
  /// Synthetic chunks (warm-up silence) are NOT passed through this hook.
  void Function(Uint8List chunk)? onAudioChunk;

  StreamingRecordingService? _recorder;
  AudioFrontEnd? _frontEnd;
  StreamingSttProvider? _provider;
  StreamSubscription<Uint8List>? _audioSubscription;
  StreamSubscription<StreamingTranscript>? _transcriptSubscription;

  final _transcriptController = StreamController<StreamingTranscript>.broadcast();
  final _eventController = StreamController<StreamingSttEventData>.broadcast();

  final StringBuffer _accumulatedTranscript = StringBuffer();
  final List<Uint8List> _pendingAudio = [];
  int _pendingBytes = 0;
  Future<void>? _connectFuture;
  bool _socketReady = false;
  bool _isActive = false;

  bool get isActive => _isActive;

  StreamingRecordingService? get recorder => _recorder;

  String get currentTranscript => _accumulatedTranscript.toString();

  Stream<StreamingTranscript> get transcripts => _transcriptController.stream;

  Stream<StreamingSttEventData> get events => _eventController.stream;

  /// Starts recording right away and opens the STT socket in parallel, so the
  /// user can speak immediately instead of waiting out the connect (worker
  /// auth + Sarvam handshake, ~1s). Audio captured before the socket is ready
  /// is queued and flushed in order once it is. A failed connect is reported
  /// as an error event, which the voice controllers already handle.
  Future<void> start() async {
    if (_isActive) {
      throw StateError('Streaming session already active');
    }

    AppLogger.info('StreamingTranscription: starting session');

    final provider = SarvamStreamingSttProvider();
    _recorder = StreamingRecordingService();
    final frontEnd = AudioFrontEnd(config: frontEndConfig);
    _frontEnd = frontEnd;
    _provider = provider;
    _socketReady = false;
    _pendingAudio.clear();
    _pendingBytes = 0;

    try {
      _connectFuture = _connectInBackground(provider);

      final audioStream = await _recorder!.startStream();
      _audioSubscription = audioStream.listen((chunk) {
        // Backup FIRST, before anything that can throw or drop the chunk.
        // The local recording is our last-resort safety net for the user.
        try {
          onAudioChunk?.call(chunk);
        } catch (e) {
          AppLogger.error('StreamingTranscription: onAudioChunk hook threw', e);
        }
        // Recognition hears the cleaned audio; the backup above kept the raw.
        final sound = frontEnd.process(chunk);
        if (sound.isEmpty) return;
        if (_socketReady) {
          provider.sendAudio(sound);
        } else {
          _pendingBytes += sound.length;
          if (_pendingBytes <= _maxPendingBytes) {
            _pendingAudio.add(sound);
          } else if (_pendingBytes - sound.length <= _maxPendingBytes) {
            // Crossed the cap on this chunk: stop queuing and tell the user
            // once. (Speech so far is still in the local backup recording.)
            AppLogger.warning('StreamingTranscription: connect too slow, queue full');
            if (!_eventController.isClosed) {
              _eventController.add(const StreamingSttEventData(
                StreamingSttEvent.error,
                message: 'Connection is too slow. Check your internet and try again.',
              ));
            }
          }
        }
      });

      _isActive = true;
      AppLogger.info('StreamingTranscription: session active (socket connecting)');
    } catch (e) {
      AppLogger.error('StreamingTranscription: failed to start', e);
      await _cleanup();
      rethrow;
    }
  }

  Future<void> _connectInBackground(StreamingSttProvider provider) async {
    try {
      await provider.connect().timeout(_connectTimeout);
      // Cancelled/restarted while connecting: this socket is no longer ours.
      if (!identical(_provider, provider)) {
        await provider.close();
        return;
      }

      // Warm up the server-side recognizer before real mic audio arrives.
      provider.sendAudio(Uint8List(_warmupSilenceBytes));

      _transcriptSubscription = provider.transcripts.listen((transcript) {
        if (transcript.text.isNotEmpty) {
          if (transcript.isFinal) {
            if (_accumulatedTranscript.isNotEmpty) {
              _accumulatedTranscript.write(' ');
            }
            _accumulatedTranscript.write(transcript.text);
            _lastFinalTextAt = DateTime.now();
          }
          _transcriptController.add(transcript);
        }
      });
      provider.events.listen((event) => _eventController.add(event));

      // Flush what was spoken while connecting, then go live.
      for (final chunk in _pendingAudio) {
        provider.sendAudio(chunk);
      }
      _pendingAudio.clear();
      _pendingBytes = 0;
      _socketReady = true;
      AppLogger.info('StreamingTranscription: socket ready');
    } catch (e) {
      if (!identical(_provider, provider)) return; // cancelled meanwhile
      AppLogger.error('StreamingTranscription: connect failed', e);
      if (!_eventController.isClosed) {
        _eventController.add(StreamingSttEventData(
          StreamingSttEvent.error,
          message: e.toString().replaceFirst('Exception: ', ''),
        ));
      }
    }
  }

  Future<void> pauseAudio() async {
    AppLogger.info('StreamingTranscription: pausing audio');
    await _recorder?.pause();
  }

  Future<void> resumeAudio() async {
    AppLogger.info('StreamingTranscription: resuming audio');
    await _recorder?.resume();
  }

  void sendFlush() {
    _provider?.sendFlush();
  }

  Future<String?> stop() async {
    if (!_isActive) return null;

    AppLogger.info('StreamingTranscription: stopping session');

    await _audioSubscription?.cancel();
    _audioSubscription = null;

    // If the user finished before the socket opened, wait for it so the
    // queued audio is flushed and transcribed.
    await _connectFuture;

    // The last few frames are still inside the front end's look-ahead.
    final tail = _frontEnd?.flush();
    if (tail != null && tail.isNotEmpty) _provider?.sendAudio(tail);
    _logFrontEnd();

    // Fire-and-forget flush — tells server to finalize any remaining buffer
    _provider?.sendFlush();

    await _waitForFinalText();

    await _recorder?.stop();
    await _provider?.close();

    _isActive = false;

    final result = _accumulatedTranscript.toString().trim();
    _lastFinalTextAt = null;
    AppLogger.info('StreamingTranscription: final transcript (${result.length} chars)');

    return result.isEmpty ? null : result;
  }

  Future<void> _waitForFinalText() async {
    final fe = _frontEnd;
    final heardSpeech = fe == null || fe.framesIn - fe.framesGated > 5;
    final limit = heardSpeech ? _maxFinalWait : _quietFinalWait;
    final started = DateTime.now();
    while (DateTime.now().difference(started) < limit) {
      await Future.delayed(const Duration(milliseconds: 100));
      final last = _lastFinalTextAt;
      if (last != null &&
          DateTime.now().difference(last) >= _settleAfterLastText) {
        return;
      }
      if (last == null && !heardSpeech &&
          DateTime.now().difference(started) >= _quietFinalWait) {
        return;
      }
    }
    if (heardSpeech && _accumulatedTranscript.isEmpty) {
      AppLogger.warning('StreamingTranscription: speech heard but no text came back in '
          '${_maxFinalWait.inSeconds}s');
    }
  }

  void _logFrontEnd() {
    final fe = _frontEnd;
    if (fe == null || fe.framesIn == 0) return;
    AppLogger.info('StreamingTranscription: audio cleanup gated '
        '${fe.framesGated}/${fe.framesIn} frames '
        '(near ${fe.nearLevelDb.toStringAsFixed(0)} dB, '
        'floor ${fe.noiseFloorDb.toStringAsFixed(0)} dB, '
        'gain ${fe.agcGainDb.toStringAsFixed(1)} dB)');
  }

  Future<void> cancel() async {
    AppLogger.info('StreamingTranscription: cancelling');
    await _cleanup();
  }

  Future<void> dispose() async {
    await _cleanup();
    await _transcriptController.close();
    await _eventController.close();
  }

  Future<void> _cleanup() async {
    _isActive = false;
    _socketReady = false;
    _pendingAudio.clear();
    _pendingBytes = 0;

    await _audioSubscription?.cancel();
    _audioSubscription = null;

    await _transcriptSubscription?.cancel();
    _transcriptSubscription = null;

    await _recorder?.dispose();
    _recorder = null;
    _frontEnd = null;

    try {
      await _provider?.close();
    } catch (_) {}
    _provider = null;

    _accumulatedTranscript.clear();
  }
}
