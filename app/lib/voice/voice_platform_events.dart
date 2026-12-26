import 'package:flutter/services.dart';

import '../desktop/native/phone_audio.dart';
import '../desktop/platform.dart';

// Share one native subscription between dictation events and optional call/dictation PCM.
final voicePlatformEvents = linuxPhone && isDesktop
    ? phoneAudio.events.stream
    : const EventChannel('dsh/voice/events').receiveBroadcastStream();
