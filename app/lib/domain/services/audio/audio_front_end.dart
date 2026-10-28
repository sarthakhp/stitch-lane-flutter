import 'dart:math' as math;
import 'dart:typed_data';

/// Which stages run. All on by default; each can be switched off from
/// settings if a phone or a voice does not suit it.
class AudioFrontEndConfig {
  final bool highPass;
  final bool proximityGate;
  final bool autoGain;

  /// A frame opens the gate when it is within this many dB of the close
  /// talker's peak level. A voice a metre away reaches the mic 15-25 dB below
  /// one at arm's length, so it never gets this close to the peak.
  final double openDepthDb;

  /// Once open, the gate stays open for frames down to this far below the peak
  /// (quieter syllables and word endings of the same talker), plus [holdMs].
  final double keepDepthDb;

  /// Frames after the last "near" frame that stay open, so word endings and
  /// short pauses are not chopped (milliseconds).
  final int holdMs;

  /// Gain applied to gated-out audio (not muted outright: a faint residue
  /// sounds natural and gives the recognizer no hard edges).
  final double gateFloorGain;

  /// Speech loudness the gain stage aims for, and the most it may add.
  final double targetDb;
  final double maxGainDb;

  const AudioFrontEndConfig({
    this.highPass = true,
    this.proximityGate = true,
    this.autoGain = true,
    this.openDepthDb = 12,
    this.keepDepthDb = 20,
    this.holdMs = 250,
    this.gateFloorGain = 0.03,
    this.targetDb = -22,
    this.maxGainDb = 9,
  });

  static const off = AudioFrontEndConfig(
      highPass: false, proximityGate: false, autoGain: false);
}

/// Cleans 16 kHz mono 16-bit PCM on its way to speech recognition.
///
/// Built for a phone held near the speaker's mouth in a busy shop, where the
/// problem is rarely steady noise but other people talking farther away:
///
///  1. a 100 Hz high-pass removes rumble, handling noise and mains hum;
///  2. a proximity gate learns how loud the close talker is and quiets
///     anything much softer, which is how a distant voice sounds at the mic.
///     A short look-ahead keeps the first syllable intact;
///  3. a slow gain stage lifts a quiet speaker toward a steady level without
///     ever amplifying the gated-out audio, then a soft limiter prevents
///     clipping.
///
/// Streaming: feed chunks of any size to [process]; output is delayed by a
/// fixed [latencyMs]. Call [flush] at the end for the last few frames. The
/// stage is deterministic, so identical input gives identical output no
/// matter how it is chunked.
class AudioFrontEnd {
  static const int sampleRate = 16000;
  static const int frameSamples = 320; // 20 ms
  static const int _frameBytes = frameSamples * 2;
  static const int _lookahead = 4; // frames kept back: 80 ms
  static const double _frameSeconds = frameSamples / sampleRate;

  static const double _voicedAboveFloorDb = 10;

  /// Quietest level ever treated as speech (dBFS), so a talker who starts at
  /// once, with no noise-only lead-in to learn from, is still detected.
  static const double _minSpeechDb = -50;
  static const double _initialFloorDb = -60;
  /// The close talker's reference level fades this slowly while they are
  /// quiet, so a customer starting to talk seconds later is still far below it.
  static const double _nearDecayDbPerSecond = 0.5;

  /// Speech louder than this at the mic is taken to be the close talker at
  /// once (a voice at arm's length is about -20 dBFS, a voice across the
  /// counter about -40).
  static const double _confidentNearDb = -36;

  /// Voiced audio heard before giving up on finding a loud talker and
  /// treating whoever is speaking as the (quiet) close talker.
  static const double _learnSeconds = 1.5;
  static const double _floorRiseDbPerSecond = 0.5;

  final AudioFrontEndConfig config;
  late final int _holdFrames = (config.holdMs / 20).round();

  AudioFrontEnd({this.config = const AudioFrontEndConfig()}) {
    _designHighPass(100);
  }

  /// Fixed delay between audio in and audio out.
  int get latencyMs => _lookahead * 20;

  // Stream state.
  final BytesBuilder _carry = BytesBuilder(copy: false);
  final List<_Frame> _delay = [];

  // High-pass biquad (direct form II transposed).
  late double _b0, _b1, _b2, _a1, _a2;
  double _z1 = 0, _z2 = 0;

  // Level tracking.
  double _noiseFloorDb = double.nan;
  double _nearDb = double.negativeInfinity;
  int _holdLeft = 0;
  bool _gateOpen = false;
  bool _calibrated = false;
  double _heardPeakDb = double.negativeInfinity;
  int _voicedWhileLearning = 0;

  // Output gain smoothing.
  double _prevGate = 1;
  double _agcGain = 1;

  // Diagnostics, for tests and the debug report.
  int framesIn = 0;
  int framesGated = 0;
  int _bytesIn = 0;
  int _bytesOut = 0;

  bool get calibrated => _calibrated;
  double get nearLevelDb => _nearDb;
  double get noiseFloorDb => _noiseFloorDb;
  double get agcGainDb => 20 * math.log(_agcGain) / math.ln10;

  void reset() {
    _carry.clear();
    _delay.clear();
    _z1 = _z2 = 0;
    _noiseFloorDb = double.nan;
    _nearDb = double.negativeInfinity;
    _holdLeft = 0;
    _gateOpen = false;
    _calibrated = false;
    _heardPeakDb = double.negativeInfinity;
    _voicedWhileLearning = 0;
    _prevGate = 1;
    _agcGain = 1;
    framesIn = 0;
    framesGated = 0;
    _bytesIn = 0;
    _bytesOut = 0;
  }

  /// Processes [pcm] (16-bit little-endian). Returns the audio that is ready,
  /// which can be empty for a tiny chunk and is always whole frames.
  Uint8List process(Uint8List pcm) {
    if (!config.highPass && !config.proximityGate && !config.autoGain) {
      return pcm;
    }
    _bytesIn += pcm.length;
    _carry.add(pcm);
    final all = _carry.takeBytes();
    final usable = all.length - (all.length % _frameBytes);
    if (usable < _frameBytes) {
      _carry.add(all);
      return Uint8List(0);
    }
    if (usable < all.length) _carry.add(Uint8List.sublistView(all, usable));

    final out = BytesBuilder(copy: false);
    final view = ByteData.sublistView(all, 0, usable);
    for (var f = 0; f < usable ~/ _frameBytes; f++) {
      final samples = Float64List(frameSamples);
      for (var i = 0; i < frameSamples; i++) {
        samples[i] = view.getInt16(f * _frameBytes + i * 2, Endian.little) / 32768.0;
      }
      final ready = _push(samples);
      if (ready != null) out.add(ready);
    }
    final bytes = out.takeBytes();
    _bytesOut += bytes.length;
    return bytes;
  }

  /// Emits what is still held back, including a final partial frame. Use when
  /// the recording ends; afterwards exactly as many bytes have come out as
  /// went in.
  Uint8List flush() {
    final out = BytesBuilder(copy: false);
    final rest = _carry.takeBytes();
    final restLength = rest.length;
    if (restLength > 0) {
      final padded = Uint8List(_frameBytes)..setRange(0, restLength, rest);
      // process() counts these bytes as input; they were counted already.
      _bytesIn -= restLength;
      final ready = process(padded);
      _bytesIn -= _frameBytes - restLength;
      _bytesOut -= ready.length;
      if (ready.isNotEmpty) out.add(ready);
    }
    while (_delay.isNotEmpty) {
      out.add(_emit(_delay.removeAt(0)));
    }
    final all = out.takeBytes();
    final owed = _bytesIn - _bytesOut;
    final result = all.length > owed ? Uint8List.sublistView(all, 0, math.max(owed, 0)) : all;
    _bytesOut += result.length;
    return result;
  }

  // ── per-frame pipeline ────────────────────────────────────────────────────

  Uint8List? _push(Float64List samples) {
    if (config.highPass) _highPass(samples);

    final levelDb = _rmsDb(samples);
    final c = _classify(levelDb);
    framesIn++;

    _delay.add(_Frame(samples, levelDb, c.open, c.strong));
    if (c.open) {
      // Pre-roll: the frames just before a near frame belong to the same
      // word, so open them too (they are still waiting in the delay line).
      for (final held in _delay) {
        held.open = true;
      }
    }
    if (_delay.length <= _lookahead) return null;
    return _emit(_delay.removeAt(0));
  }

  /// Decides whether this frame passes the gate ([open]) and whether it is
  /// clearly the close talker ([strong], the only audio the gain stage may
  /// lift).
  ({bool open, bool strong}) _classify(double levelDb) {
    if (!config.proximityGate) return (open: true, strong: true);

    // Noise floor: drops to any quieter level at once, creeps up slowly.
    if (_noiseFloorDb.isNaN) {
      _noiseFloorDb = math.min(levelDb, _initialFloorDb);
    } else if (levelDb < _noiseFloorDb) {
      _noiseFloorDb = levelDb;
    } else {
      _noiseFloorDb += _floorRiseDbPerSecond * _frameSeconds;
    }
    _noiseFloorDb = math.max(_noiseFloorDb, -85.0);

    final voicedAbove = math.max(_noiseFloorDb + _voicedAboveFloorDb, _minSpeechDb);
    final voiced = levelDb > voicedAbove;

    if (!_calibrated) {
      // Learning who the close talker is. Everything passes meanwhile, but
      // nothing is lifted: it may be someone across the counter.
      if (voiced) {
        _heardPeakDb = math.max(_heardPeakDb, levelDb);
        _voicedWhileLearning++;
        final loud = levelDb >= _confidentNearDb;
        final waitedLong = _voicedWhileLearning * _frameSeconds >= _learnSeconds;
        if (loud || waitedLong) {
          _calibrated = true;
          _nearDb = _heardPeakDb;
        }
      }
      return (open: true, strong: false);
    }

    if (voiced) {
      _nearDb = math.max(levelDb, _nearDb - _nearDecayDbPerSecond * _frameSeconds);
    } else {
      _nearDb -= _nearDecayDbPerSecond * _frameSeconds;
      _nearDb = math.max(_nearDb, voicedAbove);
    }

    // Hysteresis: it takes a strong frame to open, but a weaker one of the same
    // talker may keep it open, so trailing syllables survive while a distant
    // voice (which never gets strong) cannot open it at all.
    if (voiced && levelDb > _nearDb - config.openDepthDb) {
      _holdLeft = _holdFrames;
      _gateOpen = true;
      return (open: true, strong: true);
    }
    if (_gateOpen && voiced && levelDb > _nearDb - config.keepDepthDb) {
      return (open: true, strong: false);
    }
    if (_holdLeft > 0) {
      _holdLeft--;
      return (open: true, strong: false);
    }
    _gateOpen = false;
    return (open: false, strong: false);
  }

  Uint8List _emit(_Frame f) {
    final open = f.open;
    if (!open && config.proximityGate) framesGated++;

    // Gain stage: only learns from audio that is let through.
    if (config.autoGain && f.strong && f.levelDb > _minSpeechDb) {
      final wantDb =
          (config.targetDb - f.levelDb).clamp(0.0, config.maxGainDb).toDouble();
      final want = math.pow(10, wantDb / 20).toDouble();
      // Fall fast (loud speech must not jump), rise slowly.
      final k = want < _agcGain ? 0.5 : 0.02;
      _agcGain += (want - _agcGain) * k;
    }

    final targetGate = (config.proximityGate && !open) ? config.gateFloorGain : 1.0;
    final out = Uint8List(_frameBytes);
    final bd = ByteData.sublistView(out);
    for (var i = 0; i < frameSamples; i++) {
      final gate = _prevGate + (targetGate - _prevGate) * ((i + 1) / frameSamples);
      final y = _softLimit(f.samples[i] * gate * (config.autoGain ? _agcGain : 1.0));
      bd.setInt16(i * 2, (y * 32767).round().clamp(-32768, 32767), Endian.little);
    }
    _prevGate = targetGate;
    return out;
  }

  // ── DSP helpers ───────────────────────────────────────────────────────────

  static double _rmsDb(Float64List s) {
    var sum = 0.0;
    for (final v in s) {
      sum += v * v;
    }
    final rms = math.sqrt(sum / s.length);
    return 20 * math.log(rms + 1e-9) / math.ln10;
  }

  /// Transparent below 0.8 full scale, then bends toward 1.0.
  static double _softLimit(double x) {
    const knee = 0.8;
    final a = x.abs();
    if (a <= knee) return x;
    final y = knee + (1 - knee) * _tanh((a - knee) / (1 - knee));
    return x < 0 ? -y : y;
  }

  static double _tanh(double x) {
    final e = math.exp(2 * x);
    return (e - 1) / (e + 1);
  }

  void _designHighPass(double fc) {
    // 2nd-order Butterworth high-pass via the bilinear transform.
    final w0 = 2 * math.pi * fc / sampleRate;
    final cosw = math.cos(w0);
    final alpha = math.sin(w0) / (2 * math.sqrt1_2);
    final a0 = 1 + alpha;
    _b0 = ((1 + cosw) / 2) / a0;
    _b1 = (-(1 + cosw)) / a0;
    _b2 = ((1 + cosw) / 2) / a0;
    _a1 = (-2 * cosw) / a0;
    _a2 = (1 - alpha) / a0;
  }

  void _highPass(Float64List s) {
    for (var i = 0; i < s.length; i++) {
      final x = s[i];
      final y = _b0 * x + _z1;
      _z1 = _b1 * x - _a1 * y + _z2;
      _z2 = _b2 * x - _a2 * y;
      s[i] = y;
    }
  }
}

class _Frame {
  final Float64List samples;
  final double levelDb;
  bool open;
  final bool strong;
  _Frame(this.samples, this.levelDb, this.open, this.strong);
}
