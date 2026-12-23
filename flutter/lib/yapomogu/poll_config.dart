import 'dart:math';

import 'banners.dart';

// [agent] Task 25: how often this agent reports, read from the bridge (`GET /api/device/{id}/config`).
// Without an answer the agent keeps the built-in values; every interval gets a random spread so a
// fleet that started together (power came back at a branch) does not report in the same second.

class PollConfig {
  final Duration sysinfo;
  final Duration health;
  final Duration software;
  final Duration configPoll;
  final int startupMin;
  final int startupMax;
  final bool limitData;
  final bool paused;
  /// Home screen banners (task 36); none from an older bridge.
  final List<AgentBanner> banners;
  /// Task 44: the company wants no «Обновление компьютера» offers (panel switch); an older bridge sends nothing.
  final bool upgradeOffers;

  const PollConfig({
    required this.sysinfo,
    required this.health,
    required this.software,
    required this.configPoll,
    required this.startupMin,
    required this.startupMax,
    required this.limitData,
    required this.paused,
    this.banners = const [],
    this.upgradeOffers = true,
  });

  static const defaults = PollConfig(
    sysinfo: Duration(hours: 6), health: Duration(hours: 6), software: Duration(hours: 24),
    configPoll: Duration(minutes: 15), startupMin: 7, startupMax: 25, limitData: false, paused: false);

  static Duration _secs(Object? v, Duration fallback, {int min = 300, int max = 30 * 86400}) {
    final n = v is num ? v.toInt() : null;
    return n == null ? fallback : Duration(seconds: n.clamp(min, max));
  }

  factory PollConfig.fromJson(Map<String, dynamic> j) {
    final d = defaults;
    var lo = d.startupMin, hi = d.startupMax;
    final s = j['startup_delay_s'];
    if (s is List && s.length == 2 && s[0] is num && s[1] is num) {
      lo = (s[0] as num).toInt().clamp(0, 600);
      hi = (s[1] as num).toInt().clamp(0, 600);
      if (lo > hi) {
        final t = lo;
        lo = hi;
        hi = t;
      }
    }
    return PollConfig(
      sysinfo: _secs(j['sysinfo_s'], d.sysinfo),
      health: _secs(j['health_s'], d.health),
      software: _secs(j['software_s'], d.software),
      configPoll: _secs(j['config_poll_s'], d.configPoll, max: 86400),
      startupMin: lo,
      startupMax: hi,
      limitData: j['limit_data'] == true,
      paused: j['paused'] == true,
      banners: AgentBanner.listFromJson(j['banners']),
      upgradeOffers: j['upgrade_offers'] != false,
    );
  }

  Duration startupDelay(Random r) => Duration(seconds: startupMin + r.nextInt(startupMax - startupMin + 1));

  /// The interval plus up to 10 % at random.
  static Duration jittered(Duration d, Random r) =>
      d + Duration(milliseconds: (r.nextDouble() * d.inMilliseconds * 0.1).round());

  bool sameSchedule(PollConfig o) =>
      o.sysinfo == sysinfo && o.health == health && o.paused == paused && o.configPoll == configPoll;
}
