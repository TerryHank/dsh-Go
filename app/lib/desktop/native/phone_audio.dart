// Linux phones use the session's PulseAudio-compatible PipeWire server.
import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data' show BytesBuilder, Endian;

import 'package:flutter/services.dart';

import '../channels.dart' show DesktopChannels;

typedef PhoneAudioEvent = void Function(Map<String, Object?> event);

final phoneAudio = PhoneAudio();

Uint8List voiceWav(Uint8List pcm) {
  final out = Uint8List(pcm.length + 44);
  final data = ByteData.sublistView(out);
  void field(int offset, int value) => data.setUint32(offset, value, Endian.little);
  out.setAll(0, 'RIFF'.codeUnits);
  field(4, pcm.length + 36);
  out.setAll(8, 'WAVEfmt '.codeUnits);
  field(16, 16);
  field(20, 0x00010001);
  field(24, 16000);
  field(28, 32000);
  field(32, 0x00100002);
  out.setAll(36, 'data'.codeUnits);
  field(40, pcm.length);
  out.setAll(44, pcm);
  return out;
}

class PhoneAudio {
  final events = StreamController<Object>.broadcast();
  PhoneAudioEvent? speech;
  Process? _mic, _player;
  final _pcm = BytesBuilder(copy: false);
  final _tail = BytesBuilder(copy: false);
  int? _tap;
  String? _source, _id;
  int _session = 0, _max = 0, _quiet = 0, _pause = 45, _frame = 0;
  bool _calling = false, _mute = false, _playing = false, _barge = false, _duck = false;
  bool _stopping = false;
  Future<void>? _drain;

  void _event(String type, [Object? value]) => events.add({'type': type, 'sessionId': _session, 'value': value});

  void _sample(List<int> samples) {
    if (_stopping || _mute || (_calling && _playing && !_barge)) return;
    _tail.add(samples);
    if (_tail.length < 640) return;
    final data = _tail.takeBytes();
    var offset = 0;
    for (; offset + 640 <= data.length; offset += 640) {
      final chunk = Uint8List.sublistView(data, offset, offset + 640);
      if (_tap != null && _source == (_calling ? 'call' : 'dictation')) {
        events.add({'type': 'pcm', 'pcmSession': _tap, 'rate': 16000, 'bytes': chunk});
      }
      final pcm = ByteData.sublistView(chunk);
      var power = 0;
      for (var i = 0; i < 640; i += 2) {
        final x = pcm.getInt16(i, Endian.little);
        power += x * x;
      }
      final level = math.min(1.0, math.sqrt(power / 320) / 6500);
      if (_frame++ % 4 == 0) {
        if (_calling) {
          speech?.call({'type': 'micLevel', 'value': level});
        } else {
          _event('level', level);
        }
      }
      if (_calling) {
        final speaking = level > (_playing ? 0.19 : 0.055);
        if (!speaking && _pcm.isEmpty) continue;
        if (_pcm.isEmpty) speech?.call({'type': 'speechStart', 'over': _playing});
        _quiet = speaking ? 0 : _quiet + 1;
      }
      _pcm.add(Uint8List.fromList(chunk));
      if (_calling && (_quiet >= _pause || _pcm.length >= 32000 * 55)) {
        final audio = _pcm.takeBytes();
        if (audio.length > (_quiet + 5) * 640) {
          speech?.call({'type': 'utterance', 'wav': voiceWav(audio), 'ms': audio.length ~/ 32});
        }
        _quiet = 0;
      } else if (!_calling && _pcm.length >= _max) {
        _stopping = true;
        _event('limit');
        _mic?.kill();
        return;
      }
    }
    if (offset != data.length) _tail.add(Uint8List.fromList(data.sublist(offset)));
  }

  Future<void> _begin(bool call) async {
    if (_mic != null) throw PlatformException(code: 'microphone', message: '麦克风使用中');
    _calling = call;
    _stopping = _mute = _playing = false;
    _pcm.clear();
    _tail.clear();
    _quiet = _frame = 0;
    final p = _mic = await Process.start('/usr/bin/parec', [
      '--raw',
      '--channels=1',
      '--rate=16000',
      '--format=s16le',
      '--latency-msec=40',
      '--client-name=DSH Go',
    ]);
    unawaited(p.stderr.drain<void>());
    _drain = p.stdout.forEach(_sample);
    unawaited(
      p.exitCode.then((_) {
        if (_mic != p || _stopping) return;
        if (_calling) {
          speech?.call({'type': 'callError', 'reason': 'microphone'});
        } else {
          events.add({'sessionId': _session, 'type': 'error', 'code': 3});
        }
        unawaited(_finish());
      }),
    );
  }

  Future<Uint8List?> _finish() async {
    final p = _mic;
    if (p == null) return null;
    _stopping = true;
    p.kill();
    await p.exitCode;
    await _drain;
    _mic = null;
    _drain = null;
    _tail.clear();
    final bytes = _pcm.takeBytes();
    return !_calling && bytes.isNotEmpty ? voiceWav(bytes) : null;
  }

  Future<Object?> voiceMethod(String method, Object? arguments) async {
    final args = arguments is Map ? arguments : const {};
    switch (method) {
      case 'capabilities':
        return {'recorder': File('/usr/bin/parec').existsSync(), 'recognizer': false};
      case 'permission':
      case 'requestPermission':
        return File('/usr/bin/parec').existsSync() ? 'granted' : 'denied';
      case 'streamingPcm':
        final tap = args['pcmSession'] as int?;
        if (args['source'] != null || tap == _tap) {
          _source = args['source'] as String?;
          _tap = _source == null ? null : tap;
        }
        return null;
      case 'startRecorder':
        _session = args['sessionId'] as int;
        _max = (args['maxSeconds'] as int) * 32000;
        try {
          await _begin(false);
        } on ProcessException catch (e) {
          throw PlatformException(code: 'microphone', message: e.message);
        }
        return null;
      case 'stop':
      case 'cancel':
        if (_calling) return null;
        final wav = await _finish();
        return method == 'stop' ? wav : null;
      default:
        return DesktopChannels.notAvailable;
    }
  }

  void _halt() {
    final p = _player;
    if (p == null) return;
    _player = null;
    p.kill();
    speech?.call({'type': 'play', 'id': _id, 'what': 'stopped'});
  }

  Future<void> dispose() async {
    _halt();
    await _finish();
  }

  Future<Object?> speechMethod(String method, Object? arguments) async {
    final a = arguments is Map ? arguments : const {};
    final id = a['id'] as String?;
    final on = a['on'] == true;
    switch (method) {
      case 'open':
        _halt();
        final p = _player = await Process.start('/usr/bin/pacat', [
          '--playback',
          '--raw',
          '--format=s16le',
          '--channels=1',
          '--rate=${a['rate']}',
          '--latency-msec=100',
          '--client-name=DSH Go',
        ]);
        _id = id;
        _duck = false;
        unawaited(p.stdout.drain<void>());
        unawaited(p.stderr.drain<void>());
        unawaited(p.stdin.done.catchError((Object _) {}));
        unawaited(
          p.exitCode.then((code) {
            if (p != _player) return;
            _player = null;
            speech?.call({'type': 'play', 'id': id, 'what': code == 0 ? 'done' : 'error'});
          }),
        );
        speech?.call({'type': 'play', 'id': id, 'what': 'start'});
        return true;
      case 'write':
        final p = _player;
        if (p == null || id != _id) return -1;
        final bytes = Uint8List.fromList(a['bytes'] as Uint8List);
        if (_duck) {
          final d = ByteData.sublistView(bytes);
          for (int i = 0; i + 1 < bytes.length; i += 2) {
            d.setInt16(i, d.getInt16(i, Endian.little) ~/ 4, Endian.little);
          }
        }
        p.stdin.add(bytes);
        await p.stdin.flush();
        return 0;
      case 'waiting':
        return id == _id && _player != null ? 0 : -1;
      case 'end':
        if (id == _id) await _player?.stdin.close();
        return null;
      case 'stop':
        _halt();
        return null;
      case 'duck':
        if (id == _id) _duck = on;
        return null;
      case 'callStart':
        _barge = a['bargeIn'] == true;
        _setPause(a['pause']);
        await _begin(true);
        return 'ok';
      case 'callPause':
        _setPause(a['pause']);
        return null;
      case 'callPlaying':
        _playing = on;
        return null;
      case 'callBargeIn':
        _barge = on;
        return null;
      case 'callMute':
        _mute = on;
        if (_mute) {
          _pcm.clear();
          _tail.clear();
        }
        return null;
      case 'callStop':
        if (_calling) await _finish();
        return null;
      default:
        return null;
    }
  }

  void _setPause(Object? value) {
    _pause = switch (value) {
      'quick' => 25,
      'patient' => 75,
      _ => 45,
    };
  }
}
