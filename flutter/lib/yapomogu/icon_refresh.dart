import 'dart:io';

import 'package:shared_preferences/shared_preferences.dart';

// [agent] After an update Explorer keeps showing the old icon on the desktop shortcut and the pinned
// taskbar button: it caches icons by file path, and the new build lands at the same path. The installer
// runs elevated (often as SYSTEM via auto-update), so the per-user cache is refreshed here instead:
// once per build and per Windows user, from the agent window that runs in the user's session.

class IconRefresh {
  static const prefKey = 'yp_icon_refreshed_build';

  /// Returns true when the refresh ran. [refresh] is injectable for tests.
  static Future<bool> runOnce(int build, {Future<void> Function()? refresh}) async {
    if (build == 0) return false; // dev builds
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getInt(prefKey) == build) return false;
    await prefs.setInt(prefKey, build); // first, so a failing refresh is not retried on every start
    try {
      await (refresh ?? rebuildIconCache)();
    } catch (_) {}
    return true;
  }

  /// `ie4uinit -show` (Windows 10/11) rebuilds the user's icon cache without restarting Explorer;
  /// Windows 7/8 know only `-ClearIconCache`.
  static Future<void> rebuildIconCache() async {
    if (!Platform.isWindows) return;
    final r = await Process.run('ie4uinit.exe', ['-show']);
    if (r.exitCode != 0) await Process.run('ie4uinit.exe', ['-ClearIconCache']);
  }
}
