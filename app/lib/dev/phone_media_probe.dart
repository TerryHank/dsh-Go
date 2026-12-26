// Invoked only with an explicit local fixture directory. No model or network.
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../media/video.dart';

Future<void> checkPhoneVideo(String directory) async {
  const player = MediaVideoChannel();
  void require(bool ok, String step) {
    if (!ok) throw StateError(step);
    debugPrint('PHONE_MEDIA_OK $step');
  }

  final path = '$directory/sample.mp4';
  require((await player.poster(path))?.lengthInBytes != null, 'poster');
  final handle = await player.open(path);
  final texture = handle.texture;
  try {
    require(handle.width == 320 && handle.height == 240 && handle.durationMs >= 1900, 'open');
    await player.play(texture);
    await Future<void>.delayed(const Duration(milliseconds: 450));
    final playing = await player.state(texture);
    require(playing.playing && playing.positionMs > 0, 'play');
    await player.pause(texture);
    require(!(await player.state(texture)).playing, 'pause');
    await player.seek(texture, 850);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    require(((await player.state(texture)).positionMs - 850).abs() < 150, 'seek');
    require(await player.speed(texture, 1.5), 'speed');
  } finally {
    await player.close(texture);
  }
  try {
    await player.state(texture);
    throw StateError('closed texture still exists');
  } on PlatformException catch (error) {
    require(error.code == 'closed', 'close');
  }
  final sound = await player.open('$directory/silence.wav', audio: true);
  require(sound.durationMs > 0 && sound.width == 0, 'audio');
  await player.close(sound.texture);
  require(await File(path).exists(), 'kept original');
}
