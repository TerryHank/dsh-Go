// `dsh/app` (the phone's activity) on the desktop: bringing the window forward, and the refresh
// rate hints, which a monitor has no use for.

import 'package:flutter/services.dart';

import '../channels.dart';
import '../platform.dart';
import '../window.dart';

Future<Object?> handleAppChannel(String method, Object? arguments) async {
  switch (method) {
    case 'bringToFront':
      await DesktopWindow.instance.bringForward();
      return null;
    case 'setRefreshRateMode' || 'setFrameActive':
      if (linuxPhone) await const MethodChannel('dsh/linux-refresh').invokeMethod<int>(method, arguments);
      return null;
  }
  return DesktopChannels.notAvailable;
}
