import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:stitch_lane_app/domain/services/audio/audio_front_end.dart';

const _sr = AudioFrontEnd.sampleRate;

/// Speech-like test signal: harmonics of [f0] with a 4 Hz "syllable" envelope.
List<double> _speech(double seconds, {required double amp, double f0 = 150}) {
  final n = (seconds * _sr).round();
  return List.generate(n, (i) {
    final t = i / _sr;
    var v = 0.0;
    for (var h = 1; h <= 8; h++) {
      v += math.sin(2 * math.pi * f0 * h * t) / h;
    }
    final env = 0.55 + 0.45 * math.sin(2 * math.pi * 4 * t).abs();
    return amp * env * v / 2.0;
  });
}

List<double> _silence(double seconds) => List.filled((seconds * _sr).round(), 0.0);

List<double> _tone(double hz, double seconds, double amp) => List.generate(
    (seconds * _sr).round(), (i) => amp * math.sin(2 * math.pi * hz * i / _sr));

Uint8List _pcm(List<double> s) {
  final b = ByteData(s.length * 2);
  for (var i = 0; i < s.length; i++) {
    b.setInt16(i * 2, (s[i] * 32767).round().clamp(-32768, 32767), Endian.little);
  }
  return b.buffer.asUint8List();
}

Float64List _samples(Uint8List pcm) {
  final v = ByteData.sublistView(pcm);
  return Float64List.fromList(
      [for (var i = 0; i < pcm.length ~/ 2; i++) v.getInt16(i * 2, Endian.little) / 32768.0]);
}

double _db(Float64List s, double fromSec, double toSec) {
  final a = (fromSec * _sr).round(), b = (toSec * _sr).round();
  var sum = 0.0;
  for (var i = a; i < b && i < s.length; i++) {
    sum += s[i] * s[i];
  }
  return 20 * math.log(math.sqrt(sum / (b - a)) + 1e-12) / math.ln10;
}

Float64List _run(AudioFrontEnd fe, List<double> input, {int chunk = 4096}) {
  final bytes = _pcm(input);
  final out = BytesBuilder();
  for (var i = 0; i < bytes.length; i += chunk) {
    out.add(fe.process(Uint8List.sublistView(bytes, i, math.min(i + chunk, bytes.length))));
  }
  out.add(fe.flush());
  return _samples(out.toBytes());
}

void main() {
  group('plumbing', () {
    test('output is as long as the input once flushed', () {
      final input = _speech(1.234, amp: 0.3);
      expect(_run(AudioFrontEnd(), input).length, input.length);
    });

    test('silence stays silent and finite', () {
      final out = _run(AudioFrontEnd(), _silence(1));
      expect(out.every((v) => v.isFinite && v.abs() < 1e-3), isTrue);
    });

    test('every chunking gives identical output', () {
      final input = [..._speech(1, amp: 0.3), ..._speech(1, amp: 0.02), ..._speech(1, amp: 0.3)];
      final whole = _run(AudioFrontEnd(), input, chunk: 1 << 20);
      for (final chunk in [2, 14, 333, 641, 4096]) {
        expect(_run(AudioFrontEnd(), input, chunk: chunk), whole,
            reason: 'chunk=$chunk');
      }
    });

    test('with every stage off the bytes pass through untouched', () {
      final bytes = _pcm(_speech(0.5, amp: 0.3));
      final fe = AudioFrontEnd(config: AudioFrontEndConfig.off);
      expect(fe.process(bytes), bytes);
    });

    test('reports its latency and handles 60 s of audio quickly', () {
      final fe = AudioFrontEnd();
      expect(fe.latencyMs, 80);
      final minute = _pcm(_speech(60, amp: 0.3));
      final sw = Stopwatch()..start();
      fe.process(minute);
      expect(sw.elapsedMilliseconds, lessThan(3000));
    });
  });

  group('high-pass', () {
    test('mains hum at 50 Hz is cut hard, speech-band tones pass', () {
      final cfg = const AudioFrontEndConfig(proximityGate: false, autoGain: false);
      final hum = _run(AudioFrontEnd(config: cfg), _tone(50, 1, 0.2));
      final voice = _run(AudioFrontEnd(config: cfg), _tone(1000, 1, 0.2));
      expect(_db(hum, 0.5, 1.0), lessThan(_db(Float64List.fromList(_tone(50, 1, 0.2)), 0.5, 1.0) - 12));
      expect((_db(voice, 0.5, 1.0) - _db(Float64List.fromList(_tone(1000, 1, 0.2)), 0.5, 1.0)).abs(),
          lessThan(1.0));
    });

    test('a constant DC offset is removed', () {
      final cfg = const AudioFrontEndConfig(proximityGate: false, autoGain: false);
      final out = _run(AudioFrontEnd(config: cfg), List.filled(_sr, 0.2));
      expect(_db(out, 0.5, 1.0), lessThan(-50));
    });
  });

  group('proximity gate', () {
    // close talker, then a distant voice 22 dB quieter, then close again
    final near = 0.3, far = 0.3 * math.pow(10, -22 / 20);

    test('a distant voice is pushed far down, the close talker is kept', () {
      final input = [
        ..._speech(1.5, amp: near),
        ..._speech(1.5, amp: far.toDouble(), f0: 210),
        ..._speech(1.5, amp: near),
      ];
      final cfg = const AudioFrontEndConfig(autoGain: false);
      final out = _run(AudioFrontEnd(config: cfg), input);

      final inNear = _db(Float64List.fromList(input.sublist(0, _sr)), 0, 1);
      expect((_db(out, 0.3, 1.3) - inNear).abs(), lessThan(1.5),
          reason: 'close talker must be left alone');
      final inFar = _db(Float64List.fromList(input), 2.0, 2.7);
      // Skip the 250 ms hold after the close talker stops, and stop short of
      // the 80 ms pre-roll before the close talker returns at 3.0 s.
      expect(_db(out, 2.0, 2.7), lessThan(inFar - 20),
          reason: 'distant voice should lose at least 20 dB');
      expect((_db(out, 3.3, 4.3) - inNear).abs(), lessThan(1.5),
          reason: 'close talker comes back at full level');
    });

    test('a quiet talker on their own is never gated', () {
      final input = _speech(3, amp: 0.02);
      final out = _run(AudioFrontEnd(config: const AudioFrontEndConfig(autoGain: false, highPass: false)), input);
      final inDb = _db(Float64List.fromList(input), 0.5, 2.5);
      expect((_db(out, 0.5, 2.5) - inDb).abs(), lessThan(1.0));
    });

    test('ordinary loudness swings within the depth are kept', () {
      final input = [
        ..._speech(1.5, amp: 0.3),
        ..._speech(1.5, amp: 0.3 * math.pow(10, -10 / 20).toDouble()),
      ];
      final out = _run(AudioFrontEnd(config: const AudioFrontEndConfig(autoGain: false)), input);
      final inSoft = _db(Float64List.fromList(input), 2.0, 3.0);
      expect((_db(out, 2.0, 3.0) - inSoft).abs(), lessThan(2.0),
          reason: 'a -10 dB passage is still her voice');
    });

    test('the first syllable after a gap is not clipped (look-ahead)', () {
      final input = [
        ..._speech(1.0, amp: 0.3),
        ..._silence(1.0),
        ..._speech(1.0, amp: 0.3),
      ];
      final out = _run(AudioFrontEnd(config: const AudioFrontEndConfig(autoGain: false, highPass: false)), input);
      // Energy in the first 40 ms of the second burst vs the same slice of input.
      final inDb = _db(Float64List.fromList(input), 2.0, 2.04);
      expect(_db(out, 2.0, 2.04), greaterThan(inDb - 1.5));
    });

    test('a pause between words does not close the gate on the next word', () {
      final input = [
        ..._speech(0.6, amp: 0.3),
        ..._silence(0.2),
        ..._speech(0.6, amp: 0.3),
      ];
      final out = _run(AudioFrontEnd(config: const AudioFrontEndConfig(autoGain: false, highPass: false)), input);
      final inDb = _db(Float64List.fromList(input), 0.9, 1.3);
      expect((_db(out, 0.9, 1.3) - inDb).abs(), lessThan(1.5));
    });

    test('before any speech is heard everything passes (learning phase)', () {
      final fe = AudioFrontEnd();
      fe.process(_pcm(_silence(0.5)));
      expect(fe.calibrated, isFalse);
      fe.process(_pcm(_speech(0.5, amp: 0.3)));
      expect(fe.calibrated, isTrue);
    });

    test('noise-only input is not "calibrated" as speech', () {
      final rnd = math.Random(1);
      final noise = List.generate(_sr * 2, (_) => (rnd.nextDouble() - 0.5) * 0.004);
      final fe = AudioFrontEnd();
      _run(fe, noise);
      expect(fe.calibrated, isFalse);
    });
  });

  group('gain', () {
    test('lifts a quiet talker but never by more than the cap', () {
      final input = _speech(4, amp: 0.01);
      final out = _run(AudioFrontEnd(config: const AudioFrontEndConfig(proximityGate: false, highPass: false)), input);
      final gain = _db(out, 3, 4) - _db(Float64List.fromList(input), 3, 4);
      expect(gain, greaterThan(5));
      expect(gain, lessThan(9.5));
    });

    test('loud speech is never pushed into clipping', () {
      final out = _run(AudioFrontEnd(), _speech(2, amp: 1.6));
      expect(out.every((v) => v.abs() <= 1.0), isTrue);
    });

    test('gated-out audio is not boosted back up', () {
      final input = [
        ..._speech(2, amp: 0.3),
        ..._speech(2, amp: 0.3 * math.pow(10, -25 / 20).toDouble(), f0: 210),
      ];
      final out = _run(AudioFrontEnd(), input);
      expect(_db(out, 3, 4), lessThan(_db(Float64List.fromList(input), 3, 4) - 15));
    });
  });
}
