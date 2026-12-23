import 'dart:io';

import 'package:flutter_hbb/models/platform_model.dart';
import 'package:window_manager/window_manager.dart';

import 'attention.dart';

// [agent] The Windows half of ChatNotifier (task 41): kept apart so attention.dart is tested without
// the native bridge.

ChatNotifier windowsChatNotifier() => ChatNotifier(
      windowInFront: () async => await windowManager.isVisible() && await windowManager.isFocused(),
      show: showWindowsToast,
    );

Future<void> showWindowsToast(String title, String body) async {
  if (!Platform.isWindows) return;
  final launch = '${bind.mainUriPrefixSync()}$kYpChatUriHost';
  await Process.run('powershell', [
    '-NoProfile',
    '-NonInteractive',
    '-Command',
    toastScript(toastXml(title: title, body: body, launch: launch)),
  ]);
}
