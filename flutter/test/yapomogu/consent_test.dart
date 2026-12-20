import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_hbb/yapomogu/bridge_client.dart';
import 'package:flutter_hbb/yapomogu/sse_client.dart';
import 'package:flutter_hbb/yapomogu/agent_controller.dart';
import 'package:flutter_hbb/yapomogu/pages/consent.dart';

// Task 33: consent to personal data processing.

http.Response _json(Object body, [int status = 200]) =>
    http.Response(jsonEncode(body), status, headers: {'content-type': 'application/json; charset=utf-8'});

/// A bridge answering by "METHOD /path"; every request is recorded with its JSON body.
class _Bridge {
  final Map<String, http.Response Function(Map<String, dynamic> body)> routes;
  final List<String> calls = [];
  final List<Map<String, dynamic>> bodies = [];
  _Bridge(this.routes);

  http.Client get client => MockClient((req) async {
        final key = '${req.method} ${req.url.path}';
        calls.add(key);
        final body = req.body.isEmpty ? <String, dynamic>{} : jsonDecode(req.body) as Map<String, dynamic>;
        bodies.add(body);
        final h = routes[key];
        return h == null ? _json({'detail': 'Not Found'}, 404) : h(body);
      });

  Map<String, dynamic> bodyOf(String key) => bodies[calls.lastIndexOf(key)];
}

AgentController _ctrl(_Bridge b) {
  final c = b.client;
  final ctrl = AgentController(
    bridgeClient: BridgeClient(baseUrl: 'http://test', httpClient: c, secretHeaders: () async => {}),
    sseClient: SseClient(baseUrl: 'http://test', httpClient: c),
    getPeerId: () async => 'p1',
  );
  ctrl.peerId.value = 'p1';
  return ctrl;
}

const _consentV3 = {'required': true, 'version': 3, 'url': 'https://yapomogu.com/pd'};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('ConsentInfo', () {
    test('a registered PC must accept when the accepted version is not the current one', () {
      expect(ConsentInfo.fromJson({..._consentV3, 'accepted_version': null}).needsAcceptance, isTrue);
      expect(ConsentInfo.fromJson({..._consentV3, 'accepted_version': 2}).needsAcceptance, isTrue);
      expect(ConsentInfo.fromJson({..._consentV3, 'accepted_version': 3}).needsAcceptance, isFalse);
      expect(ConsentInfo.fromJson({'required': false, 'version': 3, 'url': '', 'accepted_version': null})
          .needsAcceptance, isFalse);
    });
    test('an older bridge without the consent field requires nothing', () {
      expect(DeviceStatus.fromJson({'status': 'confirmed'}).consent.needsAcceptance, isFalse);
      expect(DeviceStatus.fromJson({'status': 'confirmed', 'consent': {..._consentV3, 'accepted_version': 1}})
          .consent.version, 3);
    });
    test('fetchConsent: 404 from an older bridge is "not required"', () async {
      final b = _Bridge({});
      final c = await BridgeClient(baseUrl: 'http://test', httpClient: b.client, secretHeaders: () async => {})
          .fetchConsent();
      expect(c.required, isFalse);
      expect(c.known, isFalse);
    });
  });

  group('registration', () {
    test('«Далее» waits for the tick; the ticked version goes with the contact', () async {
      final b = _Bridge({
        'GET /api/consent': (_) => _json(_consentV3),
        'POST /api/identify/company': (_) => _json({'entity_id': 5, 'company_name': 'ООО Ромашка'}),
        'POST /api/identify/contact': (_) => _json({'status': 'pending'}),
      });
      final ctrl = _ctrl(b);
      await ctrl.loadConsent();
      expect(ctrl.consentOk, isFalse);

      await ctrl.submitInn('5501234567');
      expect(b.calls, isNot(contains('POST /api/identify/company')));
      expect(ctrl.step.value, SetupStep.inn);
      expect(ctrl.error.value, contains('согласие'));

      await ctrl.setConsentChecked(true);
      expect(ctrl.consentOk, isTrue);
      await ctrl.submitInn('5501234567');
      expect(ctrl.step.value, SetupStep.contact);

      await ctrl.submitContact(phone: '+79131234567');
      ctrl.stopPolling();
      expect(b.bodyOf('POST /api/identify/contact')['consent_version'], 3);
      expect(b.bodyOf('POST /api/identify/contact')['phone'], '+79131234567');
      expect(ctrl.step.value, SetupStep.waiting);
    });

    test('unticking clears it', () async {
      final ctrl = _ctrl(_Bridge({'GET /api/consent': (_) => _json(_consentV3)}));
      await ctrl.loadConsent();
      await ctrl.setConsentChecked(true);
      await ctrl.setConsentChecked(false);
      expect(ctrl.consentOk, isFalse);
    });

    test('not required (or an older bridge): registration goes on without the tick and without a version', () async {
      final b = _Bridge({
        'POST /api/identify/company': (_) => _json({'entity_id': 5, 'company_name': 'ООО Ромашка'}),
        'POST /api/identify/contact': (_) => _json({'status': 'pending'}),
      });
      final ctrl = _ctrl(b);
      await ctrl.submitInn('5501234567');
      expect(ctrl.step.value, SetupStep.contact);
      await ctrl.submitContact(name: 'Иванов Иван');
      ctrl.stopPolling();
      expect(b.bodyOf('POST /api/identify/contact').containsKey('consent_version'), isFalse);
    });

    test('422 consent_required: the text is read again and the tick is asked for again', () async {
      var version = 3;
      final b = _Bridge({
        'GET /api/consent': (_) => _json({..._consentV3, 'version': version}),
        'POST /api/identify/contact': (_) => _json({'detail': 'consent_required'}, 422),
      });
      final ctrl = _ctrl(b);
      await ctrl.loadConsent();
      await ctrl.setConsentChecked(true);
      ctrl.step.value = SetupStep.contact;
      ctrl.entityId.value = 5;
      version = 4; // the admin published a new text meanwhile
      await ctrl.submitContact(phone: '+79131234567');
      expect(ctrl.step.value, SetupStep.contact);
      expect(ctrl.consent.value!.version, 4);
      expect(ctrl.consentOk, isFalse);
      expect(ctrl.consentAskAgain.value, isTrue);
      expect(ctrl.error.value, contains('согласие'));

      await ctrl.setConsentChecked(true);
      expect(ctrl.consentCheckedVersion.value, 4);
      expect(ctrl.consentAskAgain.value, isFalse);
    });

    test('the tick survives a restart of the agent', () async {
      final ctrl = _ctrl(_Bridge({'GET /api/consent': (_) => _json(_consentV3)}));
      await ctrl.loadConsent();
      await ctrl.setConsentChecked(true);
      final again = _ctrl(_Bridge({'GET /api/consent': (_) => _json(_consentV3)}));
      await again.loadPersistedState();
      await again.loadConsent();
      expect(again.consentOk, isTrue);
    });
  });

  group('registered PC', () {
    Map<String, dynamic> status(int? accepted, {int version = 3}) => {
          'status': 'confirmed', 'contact_name': 'Иванов Иван',
          'consent': {..._consentV3, 'version': version, 'accepted_version': accepted},
        };

    test('a new consent version opens the dialog; accepting sends it and closes the dialog', () async {
      final b = _Bridge({
        'GET /api/device/status/p1': (_) => _json(status(2)),
        'POST /api/device/p1/consent': (_) => http.Response('', 204),
      });
      final ctrl = _ctrl(b);
      await ctrl.refreshIdentity();
      expect(ctrl.consentToAccept.value?.version, 3);
      expect(await ctrl.acceptConsent(), isTrue);
      expect(b.bodyOf('POST /api/device/p1/consent'), {'version': 3});
      expect(ctrl.consentToAccept.value, isNull);
    });

    test('already accepted, or no consent field from an older bridge: no dialog', () async {
      final ctrl = _ctrl(_Bridge({'GET /api/device/status/p1': (_) => _json(status(3))}));
      await ctrl.refreshIdentity();
      expect(ctrl.consentToAccept.value, isNull);
      final old = _ctrl(_Bridge({'GET /api/device/status/p1': (_) => _json({'status': 'confirmed'})}));
      await old.refreshIdentity();
      expect(old.consentToAccept.value, isNull);
    });

    test('409 consent_version_stale: the status is read again and the new version is asked for', () async {
      var current = 3;
      final b = _Bridge({
        'GET /api/device/status/p1': (_) => _json(status(2, version: current)),
        'POST /api/device/p1/consent': (body) => body['version'] == current
            ? http.Response('', 204)
            : _json({'detail': 'consent_version_stale'}, 409),
      });
      final ctrl = _ctrl(b);
      await ctrl.refreshIdentity();
      current = 4;
      expect(await ctrl.acceptConsent(), isFalse);
      expect(ctrl.consentToAccept.value?.version, 4);
      expect(ctrl.consentError.value, contains('обновился'));
      expect(await ctrl.acceptConsent(), isTrue);
      expect(ctrl.consentToAccept.value, isNull);
    });

    test('a network failure keeps the dialog open with an error', () async {
      final b = _Bridge({'GET /api/device/status/p1': (_) => _json(status(null))});
      final ctrl = _ctrl(b);
      await ctrl.refreshIdentity();
      expect(await ctrl.acceptConsent(), isFalse);
      expect(ctrl.consentToAccept.value, isNotNull);
      expect(ctrl.consentError.value, isNotEmpty);
    });

    testWidgets('the dialog cannot be passed without the tick', (t) async {
      final b = _Bridge({
        'GET /api/device/status/p1': (_) => _json(status(null)),
        'POST /api/device/p1/consent': (_) => http.Response('', 204),
      });
      final ctrl = _ctrl(b);
      await t.runAsync(ctrl.refreshIdentity);
      await t.pumpWidget(MaterialApp(home: Scaffold(body: Stack(children: [
        const Positioned.fill(child: Text('home')),
        Positioned.fill(child: ConsentGate(ctrl: ctrl)),
      ]))));
      expect(find.text('Согласие на обработку персональных данных'), findsOneWidget);
      final accept = find.widgetWithText(ElevatedButton, 'Принимаю');
      expect(t.widget<ElevatedButton>(accept).onPressed, isNull);
      await t.tap(find.byType(Checkbox));
      await t.pump();
      expect(t.widget<ElevatedButton>(accept).onPressed, isNotNull);
      await t.tap(accept);
      for (var i = 0; i < 5; i++) {
        await t.pump();
      }
      expect(b.calls, contains('POST /api/device/p1/consent'));
      expect(find.text('Согласие на обработку персональных данных'), findsNothing);
    });
  });
}
