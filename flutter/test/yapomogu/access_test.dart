import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_hbb/yapomogu/access_policy.dart';
import 'package:flutter_hbb/yapomogu/access_sync.dart';
import 'package:flutter_hbb/yapomogu/agent_secret.dart';
import 'package:flutter_hbb/yapomogu/bridge_client.dart';

http.Response _json(Object body, [int status = 200]) => http.Response.bytes(utf8.encode(jsonEncode(body)), status,
    headers: {'content-type': 'application/json'});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('planFor', () {
    test('switched on with a password: permanent password and no click', () {
      final plan = planFor(unattended: true, password: 'pw-123');
      expect(plan.permanentPassword, 'pw-123');
      expect(plan.approveMode, 'password');
      expect(plan.verificationMethod, 'use-permanent-password');
    });

    test('switched off, or no password yet: no permanent password, only «Принять» lets a technician in', () {
      // Task 41: approve-mode '' let anyone with the one-time password in without a click.
      expect(planFor(unattended: false, password: 'pw-123'),
          const AccessPlan(approveMode: 'click', verificationMethod: ''));
      expect(planFor(unattended: true, password: null), const AccessPlan(approveMode: 'click', verificationMethod: ''));
      expect(planFor(unattended: true, password: ''), const AccessPlan(approveMode: 'click', verificationMethod: ''));
    });

    test('at start the stock mode (password or click) becomes click; unattended access is left alone', () {
      expect(approveModeFix(''), 'click');
      expect(approveModeFix('click'), isNull);
      expect(approveModeFix('password'), isNull); // unattended access: permanent password, no click
    });
  });

  group('BridgeClient access', () {
    test('enroll returns the secret, and null when the bridge already gave one (409)', () async {
      var status = 200;
      final client = BridgeClient(baseUrl: 'http://test', httpClient: MockClient((req) async {
        expect(req.url.path, '/api/device/p1/enroll');
        return status == 200 ? _json({'agent_secret': 's3cret'}) : _json({'detail': 'already_enrolled'}, status);
      }));
      expect(await client.enroll('p1'), 's3cret');
      status = 409;
      expect(await client.enroll('p1'), isNull);
    });

    test('fetchAccess sends the secret and parses the state; a rejected secret is reported', () async {
      var status = 200;
      final client = BridgeClient(baseUrl: 'http://test', httpClient: MockClient((req) async {
        expect(req.url.path, '/api/device/p1/access');
        expect(req.headers['X-Agent-Secret'], 's3cret');
        return status == 200 ? _json({'unattended': true, 'password': 'pw-123'}) : _json({'detail': 'bad_agent_secret'}, status);
      }));
      final state = await client.fetchAccess('p1', 's3cret');
      expect(state!.unattended, isTrue);
      expect(state.password, 'pw-123');
      status = 401;
      expect(await client.fetchAccess('p1', 's3cret'), isNull);
      status = 403;
      expect(() => client.fetchAccess('p1', 's3cret'), throwsA(isA<AgentSecretRejected>()));
    });
  });

  group('AccessSync', () {
    setUp(AgentSecret.clearCache);

    test('takes a new secret at once when an admin reset the old one (task 17)', () async {
      SharedPreferences.setMockInitialValues({'yp_agent_secret': 'old'});
      final plans = <AccessPlan>[];
      final client = BridgeClient(baseUrl: 'http://test', httpClient: MockClient((req) async {
        if (req.url.path == '/api/device/p1/enroll') return _json({'agent_secret': 'new'});
        if (req.url.path == '/api/device/p1/service/token') return _json({'detail': 'already_enrolled'}, 409);
        return req.headers['X-Agent-Secret'] == 'new'
            ? _json({'unattended': true, 'password': 'pw-1'})
            : _json({'detail': 'bad_agent_secret'}, 403);
      }));
      final sync = AccessSync(bridge: client, getPeerId: () async => 'p1', apply: (p) async => plans.add(p));

      await sync.sync();

      expect(plans.single.permanentPassword, 'pw-1');
      expect((await SharedPreferences.getInstance()).getString('yp_agent_secret'), 'new');
      expect(await AgentSecret.get(), 'new');
    });

    test('after a registration reset the service gets its token with the new key in the same round', () async {
      SharedPreferences.setMockInitialValues({'yp_agent_secret': 'old'});
      final handed = <String>[];
      final client = BridgeClient(baseUrl: 'http://test', httpClient: MockClient((req) async {
        if (req.url.path == '/api/device/p1/enroll') return _json({'agent_secret': 'new'});
        if (req.headers['X-Agent-Secret'] != 'new') return _json({'detail': 'bad_agent_secret'}, 403);
        if (req.url.path == '/api/device/p1/service/token') return _json({'token': 'tok-2', 'expires_in': 600});
        return _json({'unattended': false, 'password': null});
      }));
      final sync = AccessSync(
          bridge: client, getPeerId: () async => 'p1', apply: (p) async {}, handOverServiceToken: (t) async => handed.add(t));

      await sync.sync();

      expect(handed, ['tok-2']);
    });

    test('enrolls once, keeps the secret and applies the plan each round', () async {
      SharedPreferences.setMockInitialValues({});
      var enrolls = 0;
      final plans = <AccessPlan>[];
      final client = BridgeClient(baseUrl: 'http://test', httpClient: MockClient((req) async {
        if (req.method == 'POST') {
          enrolls++;
          return _json({'agent_secret': 's3cret'});
        }
        expect(req.headers['X-Agent-Secret'], 's3cret');
        return _json({'unattended': true, 'password': 'pw-123'});
      }));
      final sync = AccessSync(bridge: client, getPeerId: () async => 'p1', apply: (p) async => plans.add(p));

      await sync.sync();
      await sync.sync();

      expect(enrolls, 1);
      expect(plans.length, 2);
      expect(plans.last.permanentPassword, 'pw-123');
      expect((await SharedPreferences.getInstance()).getString('yp_agent_secret'), 's3cret');
    });

    test('touches nothing while the bridge does not know the device yet', () async {
      SharedPreferences.setMockInitialValues({});
      final plans = <AccessPlan>[];
      final client = BridgeClient(
          baseUrl: 'http://test', httpClient: MockClient((req) async => _json({'detail': 'device_not_found'}, 404)));
      final sync = AccessSync(bridge: client, getPeerId: () async => 'p1', apply: (p) async => plans.add(p));

      await sync.sync();

      expect(plans, isEmpty);
      expect((await SharedPreferences.getInstance()).getString('yp_agent_secret'), isNull);
    });

    test('start enforces click approval at once, before the bridge answers (task 41)', () async {
      var enforced = 0;
      final sync = AccessSync(
          bridge: BridgeClient(baseUrl: 'http://test', httpClient: MockClient((_) async => _json({}))),
          getPeerId: () async => 'p1',
          apply: (_) async {},
          enforceClick: () async => enforced++);
      sync.start();
      sync.stop();
      expect(enforced, 1);
    });

    test('switching the mode off clears the permanent password', () async {
      SharedPreferences.setMockInitialValues({'yp_agent_secret': 's3cret'});
      final plans = <AccessPlan>[];
      final client = BridgeClient(
          baseUrl: 'http://test', httpClient: MockClient((req) async => _json({'unattended': false, 'password': null})));
      final sync = AccessSync(bridge: client, getPeerId: () async => 'p1', apply: (p) async => plans.add(p));

      await sync.sync();

      expect(plans.single.permanentPassword, isNull);
      expect(plans.single.approveMode, 'click'); // task 41: no one-time password without «Принять»
    });

    test('hands the RustDesk service its one-time enrolment token (remote jobs)', () async {
      SharedPreferences.setMockInitialValues({'yp_agent_secret': 's3cret'});
      final handed = <String>[];
      final client = BridgeClient(baseUrl: 'http://test', httpClient: MockClient((req) async {
        expect(req.headers['X-Agent-Secret'], 's3cret');
        if (req.url.path == '/api/device/p1/service/token') return _json({'token': 'tok-1', 'expires_in': 600});
        return _json({'unattended': false, 'password': null});
      }));
      final sync = AccessSync(
          bridge: client, getPeerId: () async => 'p1', apply: (p) async {}, handOverServiceToken: (t) async => handed.add(t));

      await sync.sync();

      expect(handed, ['tok-1']);
    });

    test('no token once the service is enrolled (409), and the access plan still applies', () async {
      SharedPreferences.setMockInitialValues({'yp_agent_secret': 's3cret'});
      final handed = <String>[];
      final plans = <AccessPlan>[];
      final client = BridgeClient(baseUrl: 'http://test', httpClient: MockClient((req) async {
        if (req.url.path == '/api/device/p1/service/token') return _json({'detail': 'already_enrolled'}, 409);
        return _json({'unattended': false, 'password': null});
      }));
      final sync = AccessSync(bridge: client, getPeerId: () async => 'p1', apply: (p) async => plans.add(p),
          handOverServiceToken: (t) async => handed.add(t));

      await sync.sync();

      expect(handed, isEmpty);
      expect(plans.length, 1);
    });

    test('a bridge outage leaves the settings alone', () async {
      SharedPreferences.setMockInitialValues({'yp_agent_secret': 's3cret'});
      final plans = <AccessPlan>[];
      final client = BridgeClient(baseUrl: 'http://test', httpClient: MockClient((req) async => throw Exception('offline')));
      final sync = AccessSync(bridge: client, getPeerId: () async => 'p1', apply: (p) async => plans.add(p));

      await sync.sync();

      expect(plans, isEmpty);
    });
  });
}
