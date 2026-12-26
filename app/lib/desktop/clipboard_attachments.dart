// Desktop clipboard attachment reading (images and copied files) via the
// Windows and macOS runners' `dsh/desktop` channel.
//
// Plain text stays on Flutter's own Clipboard path: when the clipboard holds
// meaningful text alongside a bitmap (e.g. copied spreadsheet cells), the
// native reader reports [DesktopClipboardNone] so text paste runs as usual.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data' show BytesBuilder;

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../l10n/l10n.dart';
import '../state/attachments.dart';
import 'platform.dart';
import 'runner_channel.dart';

sealed class DesktopClipboardAttachment {
  const DesktopClipboardAttachment();
}

final class DesktopClipboardNone extends DesktopClipboardAttachment {
  const DesktopClipboardNone();
}

final class DesktopClipboardImage extends DesktopClipboardAttachment {
  const DesktopClipboardImage(this.bytes, {this.mimeType = 'image/png'});

  final Uint8List bytes;
  final String mimeType;
}

final class DesktopClipboardFiles extends DesktopClipboardAttachment {
  const DesktopClipboardFiles(this.paths);

  final List<String> paths;
}

final class DesktopClipboardImageTooLarge extends DesktopClipboardAttachment {
  const DesktopClipboardImageTooLarge();
}

abstract class DesktopClipboardReader {
  Future<bool> hasAttachment();
  Future<DesktopClipboardAttachment> readAttachment({int maxImageBytes = maxImageBytes});
}

class RunnerClipboardReader implements DesktopClipboardReader {
  const RunnerClipboardReader({MethodChannel? channel, this.supported}) : _channel = channel ?? runnerChannel;

  final MethodChannel _channel;

  /// Null: as this system's runner has it.
  final bool? supported;

  bool get _supported => supported ?? hasRunnerChannel;

  @override
  Future<bool> hasAttachment() async {
    if (linuxPhone && supported == null) return (await _phoneType()) != null;
    if (!_supported) return false;
    try {
      return await _channel.invokeMethod<bool>('hasClipboardAttachment') ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  @override
  Future<DesktopClipboardAttachment> readAttachment({int maxImageBytes = maxImageBytes}) async {
    if (linuxPhone && supported == null) return _phoneAttachment(maxImageBytes);
    if (!_supported) return const DesktopClipboardNone();
    try {
      final raw = await _channel.invokeMapMethod<String, Object?>(
        'readClipboardAttachment',
        {'maxImageBytes': maxImageBytes},
      );
      if (raw == null) return const DesktopClipboardNone();
      return switch (raw['kind']) {
        'files' => switch (raw['paths']) {
          final List<Object?> paths => DesktopClipboardFiles([
            for (final item in paths)
              if (item is String && item.isNotEmpty) item,
          ]),
          _ => const DesktopClipboardNone(),
        },
        'image' => switch (raw['bytes']) {
          final Uint8List bytes when bytes.isNotEmpty => DesktopClipboardImage(
            bytes,
            mimeType: raw['mimeType'] is String ? raw['mimeType']! as String : 'image/png',
          ),
          _ => const DesktopClipboardNone(),
        },
        'image_too_large' => const DesktopClipboardImageTooLarge(),
        _ => const DesktopClipboardNone(),
      };
    } on MissingPluginException {
      return const DesktopClipboardNone();
    } on PlatformException {
      return const DesktopClipboardNone();
    }
  }
}

String? phoneAttachmentType(Iterable<String> formats) {
  if (formats.contains('text/uri-list')) return 'text/uri-list';
  if (formats.any((f) => f.startsWith('text/plain'))) return null;
  for (final type in ['image/png', 'image/jpeg', 'image/gif', 'image/webp']) {
    if (formats.contains(type)) return type;
  }
  return null;
}

Future<String?> _phoneType() async {
  try {
    final result = await Process.run('/usr/bin/wl-paste', ['--list-types']);
    if (result.exitCode == 0) return phoneAttachmentType(const LineSplitter().convert(result.stdout as String));
  } on IOException {
    return null;
  }
  return null;
}

Future<DesktopClipboardAttachment> _phoneAttachment(int limit) async {
  final type = await _phoneType();
  if (type == null) return const DesktopClipboardNone();
  try {
    final p = await Process.start('/usr/bin/wl-paste', ['--no-newline', '--type', type]);
    final errors = p.stderr.drain<void>();
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in p.stdout) {
      if (bytes.length + chunk.length > limit) {
        p.kill();
        return const DesktopClipboardImageTooLarge();
      }
      bytes.add(chunk);
    }
    await errors;
    if (await p.exitCode != 0 || bytes.isEmpty) return const DesktopClipboardNone();
    if (type == 'text/uri-list') {
      final paths = <String>[];
      for (final line in const LineSplitter().convert(utf8.decode(bytes.takeBytes(), allowMalformed: false))) {
        final uri = Uri.tryParse(line);
        if (uri == null || uri.scheme != 'file' || uri.host.isNotEmpty || !uri.path.startsWith('/')) continue;
        paths.add(uri.toFilePath());
      }
      if (paths.isEmpty) return const DesktopClipboardNone();
      return DesktopClipboardFiles(paths);
    }
    return DesktopClipboardImage(bytes.takeBytes(), mimeType: type);
  } on IOException {
    return const DesktopClipboardNone();
  } on FormatException {
    return const DesktopClipboardNone();
  }
}

final desktopClipboardProvider = Provider<DesktopClipboardReader>((ref) => const RunnerClipboardReader());

/// Reads an image or copied files from the desktop clipboard into draft
/// attachments. Returns `null` when the clipboard has no attachment (or holds
/// text that should paste normally into the editor).
Future<PickedAttachments?> readDesktopClipboardAttachments(
  DesktopClipboardReader reader, {
  required int limit,
  required int heldBytes,
  int maxFile = maxFileBytes,
  int maxImage = maxImageBytes,
  int maxTotal = maxMessageBytes,
  int maxCount = maxAttachments,
  bool imagesOnly = false,
  String? countLimitMessage,
  String? imageLimitMessage,
  String? fileLimitMessage,
  String? totalLimitMessage,
}) async {
  final clip = await reader.readAttachment(maxImageBytes: maxImage);
  switch (clip) {
    case DesktopClipboardNone():
      return null;
    case DesktopClipboardImageTooLarge():
      return PickedAttachments(
        const [],
        problem: imageLimitMessage ?? appL10n.stateAttachmentImageLimit('${appL10n.fileImageName}.png'),
      );
    case DesktopClipboardImage(:final bytes, :final mimeType):
      if (limit <= 0) {
        return PickedAttachments(const [], problem: countLimitMessage ?? appL10n.chatAttachmentLimit(maxCount));
      }
      final ext = switch (mimeType) {
        'image/jpeg' => 'jpg',
        'image/gif' => 'gif',
        'image/webp' => 'webp',
        _ => 'png',
      };
      final draft = DraftAttachment.sniff('${appL10n.fileImageName}.$ext', bytes);
      if (draft.size == 0) {
        return PickedAttachments(const [], problem: appL10n.stateAttachmentEmpty(draft.name));
      }
      if (draft.size > maxImage) {
        return PickedAttachments(
          const [],
          problem: imageLimitMessage ?? appL10n.stateAttachmentImageLimit(draft.name),
        );
      }
      if (heldBytes + draft.size > maxTotal) {
        return PickedAttachments(const [], problem: totalLimitMessage ?? appL10n.stateAttachmentTotalLimit);
      }
      return PickedAttachments([draft]);
    case DesktopClipboardFiles(:final paths):
      if (paths.isEmpty) return null;
      return readAttachmentFilePaths(
        paths,
        limit: limit,
        heldBytes: heldBytes,
        maxFile: maxFile,
        maxImage: maxImage,
        maxTotal: maxTotal,
        maxCount: maxCount,
        imagesOnly: imagesOnly,
        countLimitMessage: countLimitMessage,
        imageLimitMessage: imageLimitMessage,
        fileLimitMessage: fileLimitMessage,
        totalLimitMessage: totalLimitMessage,
      );
  }
}
