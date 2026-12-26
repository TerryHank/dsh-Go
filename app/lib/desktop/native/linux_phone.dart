import 'dart:async';
import 'dart:io';
import 'dart:typed_data' show BytesBuilder;

import 'package:flutter/services.dart';

import '../channels.dart' show DesktopChannels;

Future<Object?> phonePerformance(String method, Object? args) async {
  if (method != 'snapshot') return DesktopChannels.notAvailable;
  final memory = await File('/proc/meminfo').readAsString();
  final total = int.tryParse(RegExp(r'MemTotal:\s+(\d+)').firstMatch(memory)?.group(1) ?? '');
  final battery = File('/sys/class/power_supply/battery/temp');
  final temperature = await battery.exists() ? int.tryParse((await battery.readAsString()).trim()) : null;
  final mhz = await const MethodChannel('dsh/linux-refresh').invokeMethod<int>('display');
  return {
    'sequence': DateTime.now().millisecondsSinceEpoch,
    'device': {
      'os': Platform.operatingSystem,
      'cores': Platform.numberOfProcessors,
      if (total != null) 'memoryMiB': total ~/ 1024,
      if (mhz != null && mhz > 0) 'displayMilliHz': mhz,
    },
    'thermal': {if (temperature != null) 'batteryC': temperature / 10},
  };
}

/// Use the XDG gallery, never resolve an attachment name as an absolute path.
Future<String> savePhoneMedia(Directory folder, String name, Stream<List<int>> data) async {
  if (name.isEmpty ||
      name == '.' ||
      name == '..' ||
      name.contains('/') ||
      name.contains('\\') ||
      name.contains('\x00')) {
    throw PlatformException(code: 'invalid_name');
  }
  await folder.create(recursive: true);
  final dot = name.lastIndexOf('.');
  final stem = dot > 0 ? name.substring(0, dot) : name;
  final suffix = dot > 0 ? name.substring(dot) : '';
  for (var i = 0; ; ++i) {
    final file = File('${folder.path}/${i == 0 ? stem : '$stem ($i)'}$suffix');
    try {
      await file.create(exclusive: true);
    } on PathExistsException {
      continue;
    }
    try {
      await data.pipe(file.openWrite());
      return file.path;
    } catch (_) {
      if (await file.exists()) await file.delete();
      rethrow;
    }
  }
}

Future<Object?> phoneMedia(String method, Object? arguments) async {
  final args = arguments is Map ? arguments : const {};
  final video = method == 'saveVideoFile';
  if (!video && method != 'saveImage') return DesktopChannels.notAvailable;
  final name = args['name'];
  if (name is! String) throw PlatformException(code: 'invalid_args');
  try {
    // xdg-user-dir uses the original desktop HOME, not the engine profile.
    final home = Platform.environment['DSH_GO_DESKTOP_HOME'];
    final path = await Process.run(
      '/usr/bin/xdg-user-dir',
      [video ? 'VIDEOS' : 'PICTURES'],
      environment: {'HOME': ?home, if (home != null) 'XDG_CONFIG_HOME': '$home/.config'},
    );
    final base = (path.stdout as String).trim();
    if (path.exitCode != 0 || !base.startsWith('/')) throw PlatformException(code: 'failed');
    final dir = Directory('$base/DSH Go');
    if (video && args['path'] is String) {
      final file = File(args['path'] as String);
      if (!file.isAbsolute || !await file.exists()) throw PlatformException(code: 'failed');
      return await savePhoneMedia(dir, name, file.openRead());
    }
    final bytes = args['bytes'];
    if (video || bytes is! Uint8List || bytes.isEmpty) throw PlatformException(code: 'failed');
    return await savePhoneMedia(dir, name, Stream.value(bytes));
  } on FileSystemException catch (error) {
    throw PlatformException(code: error.osError?.errorCode == 13 ? 'permission' : 'failed');
  } on IOException {
    throw PlatformException(code: 'failed');
  }
}

const _video = MethodChannel('dsh/phone-video');

Future<Object?> phoneVideo(String method, Object? arguments) async {
  if (method != 'poster') return _video.invokeMethod<Object?>(method, arguments);
  final path = arguments is Map ? arguments['path'] : null;
  if (path is! String || !path.startsWith('/') || !await File(path).exists()) return null;
  try {
    final process = await Process.start('/usr/bin/ffmpeg', [
      '-nostdin',
      '-v',
      'error',
      '-protocol_whitelist',
      'file,pipe',
      '-i',
      path,
      '-frames:v',
      '1',
      '-vf',
      'scale=512:-2',
      '-f',
      'image2pipe',
      '-vcodec',
      'mjpeg',
      '-',
    ]);
    final result = BytesBuilder(copy: false);
    final errors = process.stderr.drain<void>();
    final done = process.stdout.forEach(result.add);
    final timer = Timer(const Duration(seconds: 10), () => process.kill(ProcessSignal.sigkill));
    final code = await process.exitCode;
    timer.cancel();
    await Future.wait([errors, done]);
    return code == 0 && result.isNotEmpty ? result.takeBytes() : null;
  } on IOException {
    return null;
  }
}

final _cues = <String, String>{};
Process? _output;
String? _current;
int _generation = 0;
bool _buzzing = false;

Future<Object?> phoneFeel(String method, Object? args) async {
  try {
    switch (method) {
      case 'probe':
        return {'haptics': await File('/usr/bin/fbcli').exists(), 'sounds': await File('/usr/bin/paplay').exists()};
      case 'patterns':
        // feedbackd owns the device-specific duration and strength.
        return null;
      case 'haptic':
        if (_buzzing) return null;
        _buzzing = true;
        try {
          final event = args == 'selection' || args == 'tick' ? 'key-pressed' : 'button-pressed';
          await Process.run('/usr/bin/fbcli', ['-A', 'io.github.ccch1mneyyy.dsh_go', '-E', event, '-t', '1']);
        } finally {
          _buzzing = false;
        }
        return null;
      case 'load':
        if (args is Map) {
          for (final entry in args.entries) {
            final path = entry.value;
            if (entry.key is String && path is String && path.endsWith('.wav') && await File(path).exists()) {
              _cues[entry.key as String] = path;
            }
          }
        }
        return null;
      case 'play':
        final path = _cues[args];
        if (path == null) return null;
        final turn = ++_generation;
        _output?.kill();
        _current = args as String;
        final p = await Process.start('/usr/bin/paplay', ['--client-name=DSH Go', path]);
        if (turn != _generation) p.kill();
        if (turn == _generation) _output = p;
        unawaited(p.stdout.drain<void>());
        unawaited(p.stderr.drain<void>());
        unawaited(
          p.exitCode.then((_) {
            if (p == _output) _output = null;
          }),
        );
        return null;
      case 'stop':
      case 'stopPending':
        if (method == 'stopPending' || args == _current) {
          _generation++;
          _output?.kill();
          _output = null;
          _current = null;
        }
        return null;
      default:
        return DesktopChannels.notAvailable;
    }
  } on IOException {
    throw PlatformException(code: 'feedback_failed');
  }
}
