import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_hbb/yapomogu/bridge_client.dart';
import 'package:flutter_hbb/yapomogu/sse_client.dart';
import 'package:flutter_hbb/yapomogu/agent_controller.dart';

// Task 34: an INN that is not in GLPI leads to a connection request, not to a dead end.

http.Response _json(Object body, [int status = 200]) =>
    http.Response(jsonEncode(body), status, headers: {'content-type': 'application/json; charset=utf-8'});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late List<String> calls;
  late Map<String, Map<String, dynamic>> bodies;
  late String deviceStatus;
  late http.Response Function() newCompanyAnswer;

  AgentController make() {
    final c = MockClient((req) async {
      final key = '${req.method} ${req.url.path}';
      calls.add(key);
      if (req.body.isNotEmpty) bodies[key] = jsonDecode(req.body) as Map<String, dynamic>;
      switch (key) {
        case 'GET /api/consent':
          return _json({'required': true, 'version': 1, 'url': 'https://yapomogu.com/pd'});
        case 'POST /api/identify/company':
          return _json({'detail': 'company_not_found'}, 404);
        case 'POST /api/identify/new-company':
          return newCompanyAnswer();
        case 'GET /api/device/status/p1':
          return _json({'status': deviceStatus, 'company_name': 'ООО Новая', 'contact_name': 'Петров Пётр'});
      }
      return _json([], 200);
    });
    final ctrl = AgentController(
      bridgeClient: BridgeClient(baseUrl: 'http://test', httpClient: c, secretHeaders: () async => {}),
      sseClient: SseClient(baseUrl: 'http://test', httpClient: c),
      getPeerId: () async => 'p1',
    );
    ctrl.peerId.value = 'p1';
    return ctrl;
  }

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    calls = [];
    bodies = {};
    deviceStatus = 'pending_new_company';
    newCompanyAnswer = () => _json({'status': 'pending_new_company'});
  });

  Future<AgentController> atRequestForm() async {
    final ctrl = make();
    await ctrl.loadConsent();
    await ctrl.setConsentChecked(true);
    await ctrl.submitInn('5512345678');
    return ctrl;
  }

  test('unknown INN → the request form with that INN', () async {
    final ctrl = await atRequestForm();
    expect(ctrl.step.value, SetupStep.newCompany);
    expect(ctrl.newCompanyInn.value, '5512345678');
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('yp_step'), 'newCompany');
    expect(prefs.getString('yp_inn'), '5512345678');
  });

  test('«Отправить заявку» sends INN, name, phone and consent; then the request screen and polling', () async {
    final ctrl = await atRequestForm();
    await ctrl.submitNewCompany(name: ' Петров Пётр ', phone: '+79131234567');
    await Future.delayed(Duration.zero);
    ctrl.stopPolling();
    expect(bodies['POST /api/identify/new-company'], {
      'peer_id': 'p1', 'inn': '5512345678', 'name': 'Петров Пётр', 'phone': '+79131234567', 'consent_version': 1,
    });
    expect(ctrl.step.value, SetupStep.newCompanyPending);
    expect(calls, contains('GET /api/device/status/p1'));
  });

  test('no request without the consent tick', () async {
    final ctrl = await atRequestForm();
    await ctrl.setConsentChecked(false);
    await ctrl.submitNewCompany(name: 'Петров Пётр', phone: '+79131234567');
    expect(calls, isNot(contains('POST /api/identify/new-company')));
    expect(ctrl.step.value, SetupStep.newCompany);
  });

  test('422 consent_required on the request asks for the tick again', () async {
    final ctrl = await atRequestForm();
    newCompanyAnswer = () => _json({'detail': 'consent_required'}, 422);
    await ctrl.submitNewCompany(name: 'Петров Пётр', phone: '+79131234567');
    expect(ctrl.step.value, SetupStep.newCompany);
    expect(ctrl.consentOk, isFalse);
    expect(ctrl.consentAskAgain.value, isTrue);
  });

  test('a failed request keeps the form and shows the hotline', () async {
    final ctrl = await atRequestForm();
    newCompanyAnswer = () => _json({'detail': 'boom'}, 500);
    await ctrl.submitNewCompany(name: 'Петров Пётр', phone: '+79131234567');
    expect(ctrl.step.value, SetupStep.newCompany);
    expect(ctrl.error.value, contains(kYpHotlinePhone));
  });

  test('«Изменить ИНН» goes back', () async {
    final ctrl = await atRequestForm();
    await ctrl.backToInn();
    expect(ctrl.step.value, SetupStep.inn);
  });

  test('pending_new_company → pending → confirmed: the normal flow continues', () async {
    final ctrl = await atRequestForm();
    await ctrl.submitNewCompany(name: 'Петров Пётр', phone: '+79131234567');
    ctrl.stopPolling();
    expect(ctrl.step.value, SetupStep.newCompanyPending);

    deviceStatus = 'pending'; // a technician linked the PC to the company that appeared in GLPI
    ctrl.startPolling();
    await Future.delayed(Duration.zero);
    await Future.delayed(Duration.zero);
    ctrl.stopPolling();
    expect(ctrl.step.value, SetupStep.waiting);

    deviceStatus = 'confirmed';
    ctrl.startPolling();
    await Future.delayed(Duration.zero);
    await Future.delayed(Duration.zero);
    ctrl.stopPolling();
    expect(ctrl.step.value, SetupStep.confirmed);
    expect(ctrl.companyName.value, 'ООО Новая');
    ctrl.onClose();
  });

  test('a restarted agent with a sent request keeps polling and shows the request screen', () async {
    SharedPreferences.setMockInitialValues({'yp_step': 'newCompanyPending', 'yp_inn': '5512345678'});
    final ctrl = make();
    await ctrl.loadPersistedState();
    await Future.delayed(Duration.zero);
    ctrl.stopPolling();
    expect(ctrl.step.value, SetupStep.newCompanyPending);
    expect(calls, contains('GET /api/device/status/p1'));
  });

  test('a waiting PC whose bridge says pending_new_company shows the request screen', () async {
    final ctrl = make();
    ctrl.step.value = SetupStep.waiting;
    ctrl.startPolling();
    await Future.delayed(Duration.zero);
    await Future.delayed(Duration.zero);
    ctrl.stopPolling();
    expect(ctrl.step.value, SetupStep.newCompanyPending);
  });
}
