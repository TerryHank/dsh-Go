import 'dart:io';

import 'package:dsh_app/desktop/clipboard_attachments.dart';
import 'package:dsh_app/desktop/native/linux_phone.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory dir;
  test('clipboard prioritizes local files and leaves plain text alone', () {
    expect(phoneAttachmentType(['text/plain', 'image/png']), isNull);
    expect(phoneAttachmentType(['image/jpeg']), 'image/jpeg');
    expect(phoneAttachmentType(['text/plain', 'text/uri-list']), 'text/uri-list');
  });
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('dsh-test-album-');
  });
  tearDown(() async {
    await dir.delete(recursive: true);
  });

  test('save to gallery twice keeps both originals', () async {
    final first = await savePhoneMedia(dir, '照片.png', Stream.value([1, 2]));
    final second = await savePhoneMedia(dir, '照片.png', Stream.value([3, 4]));
    expect(first, isNot(second));
    expect(await File(first).readAsBytes(), [1, 2]);
    expect(await File(second).readAsBytes(), [3, 4]);
  });
  test('reject absolute and relative paths', () async {
    for (final name in ['../bad.jpg', '/tmp/image.jpg', '..', 'a/b', r'a\b']) {
      await expectLater(savePhoneMedia(dir, name, Stream.value([1])), throwsA(isA<PlatformException>()));
    }
    expect(dir.listSync(), isEmpty);
  });
  test('cancelled stream leaves no incomplete video', () async {
    await expectLater(
      savePhoneMedia(dir, 'movie.mp4', Stream.error(StateError('interrupted'))),
      throwsA(isA<StateError>()),
    );
    expect(dir.listSync(), isEmpty);
  });
}
