// Whether this run is the desktop app (docs/design/desktop.md): one Flutter app, the
// screens change on a computer.

import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';

/// Tests run on a computer too: they say which layout they mean.
@visibleForTesting
bool? debugDesktop;

/// The window's own title bar (desktop/ui/desktop_title_bar.dart): what a dialog leaves free.
const desktopTitleBar = 40.0;

/// Ctrl on Windows and Linux, ⌘ on a Mac.
bool get desktopUsesMeta => defaultTargetPlatform == TargetPlatform.macOS;

/// [key] with the system's command modifier, as a sentence writes it: 「Ctrl+K」, 「⌘K」.
String commandKeysInText(String key) => desktopUsesMeta ? '⌘$key' : 'Ctrl+$key';

// Keep the Linux process, storage and host bridges even when the screen is a phone.
const linuxPhone = bool.fromEnvironment('DSH_LINUX_PHONE');
bool get desktopLayout => isDesktop && !linuxPhone;

bool get isDesktop => debugDesktop ?? (Platform.isWindows || Platform.isMacOS || Platform.isLinux);
