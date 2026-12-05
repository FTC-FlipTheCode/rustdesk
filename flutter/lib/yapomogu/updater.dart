import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'bridge_client.dart';
import 'build_info.dart';

// [agent] Auto-update: every 6 h ask the bridge which build this computer should run
// (pilots first, the rest two days later), download it, check SHA-256 and reinstall
// silently over the current installation. Never during a technician's session.
//
// Task 27: a random 1-15 min pause before the download (the fleet must not fetch 25 MB at once),
// a hung installer from an earlier round is stopped and old downloads removed, the install writes a
// log, and the next start reports the result — a failed one with the log's tail for the panel.

class UpdateResult {
  final int build;
  final bool ok;
  final String error;
  final String log;
  const UpdateResult(this.build, this.ok, {this.error = '', this.log = ''});
}

/// «An update to build N was started at T» — on disk, so the next start (the new build, or the old one
/// after a failed install) knows how it went.
class UpdateMarker {
  final Directory dir;
  UpdateMarker(this.dir);

  static const giveUpAfter = Duration(minutes: 30);
  static const logMax = 20000;

  File get _marker => File('${dir.path}${Platform.pathSeparator}update.json');
  File get log => File('${dir.path}${Platform.pathSeparator}update.log');

  Future<void> write(int build, DateTime at) async {
    await dir.create(recursive: true);
    if (await log.exists()) await log.delete();
    await _marker.writeAsString(jsonEncode({'build': build, 'started_at': at.toIso8601String()}), flush: true);
  }

  /// What to report now, or null (nothing pending, or the installer may still be running).
  Future<UpdateResult?> outcome(int currentBuild, DateTime now) async {
    if (!await _marker.exists()) return null;
    int build;
    DateTime started;
    try {
      final j = jsonDecode(await _marker.readAsString()) as Map<String, dynamic>;
      build = j['build'] as int;
      started = DateTime.parse(j['started_at'] as String);
    } catch (_) {
      await _marker.delete();
      return null;
    }
    if (currentBuild >= build) {
      await _marker.delete();
      return UpdateResult(build, true);
    }
    if (now.difference(started) < giveUpAfter) return null;
    await _marker.delete();
    var text = '';
    try {
      if (await log.exists()) text = await log.readAsString();
    } catch (_) {}
    final tail = text.length > logMax ? text.substring(text.length - logMax) : text;
    final exit = RegExp(r'exit=(-?\d+)').allMatches(text).map((m) => m.group(1)).lastOrNull;
    final error = exit != null && exit != '0'
        ? 'установщик завершился с кодом $exit'
        : 'сборка $build не запустилась за ${giveUpAfter.inMinutes} мин после установки';
    return UpdateResult(build, false, error: error, log: tail);
  }
}

class AgentUpdater {
  final BridgeClient bridge;
  final Future<String> Function() getPeerId;
  /// Fleet pause (task 25): no update checks while it is on.
  final bool Function() isPaused;
  AgentUpdater({required this.bridge, required this.getPeerId, bool Function()? isPaused})
      : isPaused = isPaused ?? (() => false);

  static const _firstCheck = Duration(minutes: 10);
  static const _interval = Duration(hours: 6);
  static final _random = Random();
  Timer? _timer;
  bool _busy = false;

  static Directory get workDir => Directory('${Directory.systemTemp.path}\\yapomogu-update');
  final marker = UpdateMarker(workDir);

  static Duration downloadDelay([Random? r]) => Duration(seconds: 60 + (r ?? _random).nextInt(841));

  void start() {
    if (!Platform.isWindows || kYpBuild == 0) return; // dev builds never replace themselves
    Timer(_firstCheck, () async {
      await reportLast();
      await check();
    });
    _timer = Timer.periodic(_interval, (_) => check());
  }

  void stop() => _timer?.cancel();

  /// How the update started last time went (this process is the new build, or the old one after a failure).
  Future<void> reportLast() async {
    try {
      final r = await marker.outcome(kYpBuild, DateTime.now());
      if (r != null) {
        await bridge.reportUpdate(await getPeerId(), build: r.build, ok: r.ok, error: r.error, log: r.log);
      }
    } catch (_) {
      // the bridge sees the build in the next update check anyway
    }
  }

  Future<void> check() async {
    if (_busy || isPaused()) return;
    _busy = true;
    try {
      await reportLast();
      final update = await bridge.checkUpdate(await getPeerId(), kYpBuild);
      if (update == null) return;
      await Future.delayed(downloadDelay());
      if (isPaused() || await technicianConnected()) return;
      await _cleanup();
      final exe = File('${Directory.systemTemp.path}\\yapomogu-agent-${update.build}.exe');
      await exe.writeAsBytes(await bridge.download(update.url), flush: true);
      if (await fileSha256(exe.path) != update.sha256.toLowerCase()) {
        await exe.delete();
        return;
      }
      await marker.write(update.build, DateTime.now());
      // The installer stops every running copy of the agent, this one included: PowerShell outlives
      // us and writes the installer's output and exit code to the log the next start reads.
      final q = (String s) => s.replaceAll("'", "''");
      await Process.start('powershell', [
        '-NoProfile', '-NonInteractive', '-WindowStyle', 'Hidden', '-Command',
        "\$l='${q(marker.log.path)}'; & '${q(exe.path)}' --silent-install *>&1 | Out-File -Append -Encoding utf8 \$l; "
            "Add-Content -Path \$l -Value ('exit=' + \$LASTEXITCODE)",
      ], mode: ProcessStartMode.detached);
    } catch (_) {
      // next round retries
    } finally {
      _busy = false;
    }
  }

  /// A hung installer from an earlier round (> 30 min) is stopped; old downloads are removed.
  Future<void> _cleanup() async {
    final temp = Directory.systemTemp.path.replaceAll("'", "''");
    await _powershell("Get-CimInstance Win32_Process | Where-Object { \$_.ExecutablePath -like '$temp\\yapomogu-agent-*.exe' "
        "-and \$_.CreationDate -lt (Get-Date).AddMinutes(-30) } | ForEach-Object { Stop-Process -Id \$_.ProcessId -Force -ErrorAction SilentlyContinue }");
    try {
      await for (final f in Directory.systemTemp.list()) {
        final name = f.path.split('\\').last;
        if (f is File && RegExp(r'^yapomogu-agent-\d+\.exe$').hasMatch(name)) {
          try {
            await f.delete();
          } catch (_) {} // still running: next time
        }
      }
    } catch (_) {}
  }
}

Future<String> _powershell(String script) async {
  final r = await Process.run('powershell', ['-NoProfile', '-NonInteractive', '-Command', script]);
  return (r.stdout as String).trim();
}

Future<String> fileSha256(String path) async =>
    (await _powershell("(Get-FileHash -Algorithm SHA256 -LiteralPath '${path.replaceAll("'", "''")}').Hash")).toLowerCase();

/// A connection-manager process (`--cm`) exists only while someone is connected.
Future<bool> technicianConnected() async {
  final name = Platform.resolvedExecutable.split('\\').last.replaceAll("'", "''");
  final out = await _powershell(
      "@(Get-CimInstance Win32_Process -Filter \"Name='$name'\" | Where-Object { \$_.CommandLine -like '*--cm*' }).Count");
  return (int.tryParse(out) ?? 1) > 0; // unknown → assume busy, try later
}
