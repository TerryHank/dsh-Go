import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

import '../channels.dart' show DesktopChannels;

final _posted = <(String, String), int>{};

Future<int> _notify(String method, int id, String text) async {
  final helper = '${File(Platform.resolvedExecutable).parent.path}/data/notify.py';
  try {
    final process = await Process.start('/usr/bin/python3', ['-B', helper]);
    final out = process.stdout.transform(utf8.decoder).join();
    final errors = process.stderr.drain<void>();
    process.stdin.add(utf8.encode(jsonEncode({'id': id, 'method': method, 'text': text})));
    await process.stdin.close();
    final code = await process.exitCode;
    await errors;
    final value = int.tryParse((await out).trim());
    if (code != 0 || (method == 'show' && value == null)) {
      throw PlatformException(code: 'notification_failed');
    }
    return value ?? 0;
  } on IOException {
    throw PlatformException(code: 'notification_unavailable');
  }
}

Future<Object?> phoneNotification(String method, Object? arguments) async {
  final args = arguments is Map ? arguments : const {};
  final key = ('${args['group']}', '${args['key']}');
  switch (method) {
    case 'status':
      return {'enabled': Platform.environment.containsKey('DBUS_SESSION_BUS_ADDRESS')};
    case 'requestPermission':
      return Platform.environment.containsKey('DBUS_SESSION_BUS_ADDRESS');
    case 'show':
      // Only the public version belongs on a potentially locked phone screen.
      _posted[key] = await _notify('show', _posted[key] ?? 0, args['publicText'] as String? ?? 'DSH Go');
      return null;
    case 'cancel':
    case 'cancelGroup':
    case 'cancelAll':
      for (final entry in _posted.entries.toList()) {
        if (method == 'cancel' && entry.key != key) continue;
        if (method == 'cancelGroup' && entry.key.$1 != key.$1) continue;
        await _notify('cancel', entry.value, '');
        if (_posted[entry.key] == entry.value) _posted.remove(entry.key);
      }
      return null;
    default:
      return DesktopChannels.notAvailable;
  }
}
