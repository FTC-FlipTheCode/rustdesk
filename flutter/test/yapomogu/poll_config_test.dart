import 'dart:convert';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:flutter_hbb/yapomogu/bridge_client.dart';
import 'package:flutter_hbb/yapomogu/poll_config.dart';

void main() {
  group('PollConfig', () {
    test('defaults when the server does not answer', () {
      const c = PollConfig.defaults;
      expect(c.sysinfo, const Duration(hours: 6));
      expect(c.health, const Duration(hours: 6));
      expect(c.configPoll, const Duration(minutes: 15));
      expect(c.paused, isFalse);
    });

    test('reads the server values and clamps nonsense', () {
      final c = PollConfig.fromJson({
        'sysinfo_s': 1200, 'health_s': 3600, 'software_s': 86400, 'checks_poll_s': 900, 'config_poll_s': 5,
        'startup_delay_s': [30, 10], 'limit_data': true, 'paused': true,
      });
      expect(c.sysinfo, const Duration(minutes: 20));
      expect(c.health, const Duration(hours: 1));
      expect(c.configPoll, const Duration(minutes: 5)); // at least 5 min
      expect(c.startupMin, 10);
      expect(c.startupMax, 30);
      expect(c.limitData, isTrue);
      expect(c.paused, isTrue);
    });

    test('startup delay stays inside its range', () {
      final c = PollConfig.fromJson({'startup_delay_s': [7, 25]});
      final r = Random(1);
      for (var i = 0; i < 50; i++) {
        final d = c.startupDelay(r).inSeconds;
        expect(d, inInclusiveRange(7, 25));
      }
    });

    test('jitter spreads an interval by up to 10 %', () {
      final r = Random(2);
      for (var i = 0; i < 50; i++) {
        final d = PollConfig.jittered(const Duration(minutes: 100), r);
        expect(d.inSeconds, inInclusiveRange(6000, 6600));
      }
    });
  });

  group('BridgeClient', () {
    test('fetchConfig parses the config', () async {
      final client = BridgeClient(baseUrl: 'http://test', secretHeaders: () async => {},
          httpClient: MockClient((req) async {
        expect(req.url.path, '/api/device/p1/config');
        return http.Response(jsonEncode({'sysinfo_s': 600, 'paused': true}), 200);
      }));
      final c = await client.fetchConfig('p1');
      expect(c.sysinfo, const Duration(minutes: 10));
      expect(c.paused, isTrue);
    });

    test('reportUpdate posts the result with the log', () async {
      Map<String, dynamic>? sent;
      final client = BridgeClient(baseUrl: 'http://test', secretHeaders: () async => {'X-Agent-Secret': 's'},
          httpClient: MockClient((req) async {
        expect(req.url.path, '/api/device/p1/update-report');
        expect(req.headers['X-Agent-Secret'], 's');
        sent = jsonDecode(req.body) as Map<String, dynamic>;
        return http.Response('{"ok":true}', 200);
      }));
      await client.reportUpdate('p1', build: 105, ok: false, error: 'exit 1', log: 'tail');
      expect(sent, {'build': 105, 'ok': false, 'error': 'exit 1', 'log': 'tail'});
    });
  });
}
