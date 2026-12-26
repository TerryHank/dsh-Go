import 'dart:typed_data';

import 'package:dsh_app/desktop/native/phone_audio.dart';
import 'package:dsh_app/desktop/platform.dart';
import 'package:dsh_app/desktop/local_computer.dart';
import 'package:dsh_app/state/hosts_state.dart';
import 'package:dsh_app/voice/voice_platform_events.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('Linux phone uses mobile UI without switching to an Android guest', () async {
    final simulatedDesktop = debugDesktop;
    debugDesktop = null;
    addTearDown(() => debugDesktop = simulatedDesktop);
    expect(isDesktop, isTrue);
    final level = voicePlatformEvents.first;
    phoneAudio.events.add({'type': 'level', 'value': 0.5});
    expect(await level, {'type': 'level', 'value': 0.5});
    expect(desktopLayout, isFalse);
    final container = ProviderContainer(overrides: thisComputerOverrides());
    addTearDown(container.dispose);
    expect(container.read(defaultHostProvider), HostRef.thisComputer);
  }, skip: !linuxPhone);

  test('voice payload is mono 16 kHz little endian WAV', () {
    final pcm = Uint8List.fromList([1, 2, 3, 4]);
    final output = voiceWav(pcm);
    final header = ByteData.sublistView(output);
    expect(output.length, 48);
    expect(header.getUint32(4, Endian.little), 40);
    expect(header.getUint16(22, Endian.little), 1);
    expect(header.getUint32(24, Endian.little), 16000);
    expect(header.getUint16(34, Endian.little), 16);
    expect(header.getUint32(40, Endian.little), pcm.length);
    expect(output.sublist(44), pcm);
  });
}
