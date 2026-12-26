// The fixture server exposes a private null sink and its monitor only.
import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:dsh_app/desktop/native/phone_audio.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final env = Platform.environment;
  final isolated = env['PULSE_SINK'] == 'dsh_test' &&
      env['PULSE_SOURCE'] == 'dsh_test.monitor' &&
      env['PULSE_SERVER']?.endsWith('/audio-test/qa.sock') == true;
  test('16 kHz playback travels through a private monitor to a valid WAV', () async {
    final audio = PhoneAudio();
    addTearDown(audio.dispose);
    final done = Completer<void>();
    audio.speech = (event) {
      if (event['type'] == 'play' && event['what'] == 'done') done.complete();
    };
    await audio.voiceMethod('startRecorder', {'maxSeconds': 8, 'sessionId': 17});
    await Future<void>.delayed(const Duration(milliseconds: 300));
    final tone = ByteData(16000);
    for (var i = 0; i < 8000; i++) {
      tone.setInt16(2 * i, (sin(2 * pi * 440 * i / 16000) * 8000).round(), Endian.little);
    }
    const stream = {'id': 'test', 'rate': 16000};
    expect(await audio.speechMethod('open', stream), true);
    expect(await audio.speechMethod('write', {...stream, 'bytes': tone.buffer.asUint8List()}), 0);
    await audio.speechMethod('end', stream);
    await done.future.timeout(const Duration(seconds: 6));
    await Future<void>.delayed(const Duration(milliseconds: 350));
    final wav = (await audio.voiceMethod('stop', null)) as Uint8List;
    expect(String.fromCharCodes(wav.take(4)), 'RIFF');
    expect(wav.length, greaterThan(16000));
    final pcm = ByteData.sublistView(wav, 44);
    int peak = 0;
    for (var i = 0; i < pcm.lengthInBytes; i += 2) {
      peak = max(peak, pcm.getInt16(i, Endian.little).abs());
    }
    expect(peak, greaterThan(1000));
  }, skip: !isolated);
}
