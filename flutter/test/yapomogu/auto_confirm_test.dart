import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_hbb/yapomogu/agent_secret.dart';
import 'package:flutter_hbb/yapomogu/bridge_client.dart';
import 'package:flutter_hbb/yapomogu/sse_client.dart';
import 'package:flutter_hbb/yapomogu/agent_controller.dart';

// Task 42: the employee picks the branch after the INN and the PC is connected at once; a PC the RustDesk
// service connected with the branch's GPO key opens straight on the home screen and asks the name once.

http.Response _json(Object body, [int status = 200]) =>
    http.Response(jsonEncode(body), status, headers: {'content-type': 'application/json; charset=utf-8'});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late List<String> calls;
  late Map<String, Map<String, dynamic>> bodies;
  late http.Response Function() status;
  late http.Response Function() contactAnswer;

  AgentController make() {
    final c = MockClient((req) async {
      final key = '${req.method} ${req.url.path}';
      calls.add(key);
      if (req.body.isNotEmpty) bodies[key] = jsonDecode(req.body) as Map<String, dynamic>;
      switch (key) {
        case 'GET /api/consent':
          return _json({'required': true, 'version': 1, 'url': 'https://yapomogu.com/pd'});
        case 'POST /api/identify/company':
          return _json({
            'entity_id': 42,
            'company_name': 'ООО Ромашка',
            'branches': [
              {'id': 7, 'name': 'Левый берег'},
              {'id': 3, 'name': 'Центр'},
            ],
          });
        case 'POST /api/identify/contact':
          return contactAnswer();
        case 'POST /api/device/p1/enroll':
          return _json({'agent_secret': 'secret-1'});
        case 'GET /api/device/status/p1':
          return status();
        case 'POST /api/device/p1/contact':
          return _json({'matched': true});
      }
      return _json([], 200);
    });
    final ctrl = AgentController(
      bridgeClient: BridgeClient(baseUrl: 'http://test', httpClient: c, secretHeaders: AgentSecret.headers),
      sseClient: SseClient(baseUrl: 'http://test', httpClient: c),
      getPeerId: () async => 'p1',
    );
    ctrl.peerId.value = 'p1';
    return ctrl;
  }

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    AgentSecret.clearCache();
    calls = [];
    bodies = {};
    status = () => _json({'detail': 'device_not_found'}, 404);
    contactAnswer = () => _json({'status': 'confirmed', 'glpi_contact_id': null});
  });

  Future<AgentController> atContactStep() async {
    final ctrl = make();
    await ctrl.loadConsent();
    await ctrl.setConsentChecked(true);
    await ctrl.submitInn('7712345678');
    return ctrl;
  }

  test('CompanyInfo carries the branches; an older bridge sends none', () {
    final info = CompanyInfo.fromJson({
      'entity_id': 1,
      'company_name': 'X',
      'branches': [
        {'id': 3, 'name': 'Центр'}
      ],
    });
    expect(info.branches.single.name, 'Центр');
    expect(CompanyInfo.fromJson({'entity_id': 1, 'company_name': 'X'}).branches, isEmpty);
  });

  test('DeviceStatus.contactMissing', () {
    expect(DeviceStatus.fromJson({'status': 'confirmed', 'contact_missing': true}).contactMissing, isTrue);
    expect(DeviceStatus.fromJson({'status': 'confirmed'}).contactMissing, isFalse);
  });

  test('the INN step remembers the company\'s branches', () async {
    final ctrl = await atContactStep();
    expect(ctrl.step.value, SetupStep.contact);
    expect(ctrl.branches.map((b) => b.name), ['Левый берег', 'Центр']);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getStringList('yp_branches'), ['7\tЛевый берег', '3\tЦентр']);
  });

  test('a picked branch connects the PC at once — no waiting screen', () async {
    final ctrl = await atContactStep();
    status = () => _json({'status': 'confirmed', 'company_name': 'ООО Ромашка', 'branch_name': 'Центр'});

    await ctrl.submitContact(phone: '+79131234567', branchId: 3);

    expect(bodies['POST /api/identify/contact'], {
      'peer_id': 'p1', 'entity_id': 42, 'phone': '+79131234567', 'consent_version': 1, 'branch_id': 3,
    });
    expect(ctrl.step.value, SetupStep.confirmed);
    expect(ctrl.branchName.value, 'Центр');
    expect((await SharedPreferences.getInstance()).getString('yp_step'), 'confirmed');
    ctrl.onClose();
  });

  test('once connected the agent takes its access key at once, not at the next hourly check', () async {
    final ctrl = await atContactStep();
    var asked = 0;
    ctrl.checkAccessNow = () => asked++;
    status = () => _json({'status': 'confirmed', 'company_name': 'ООО Ромашка', 'branch_name': 'Центр'});

    await ctrl.submitContact(phone: '+79131234567', branchId: 3);

    expect(asked, 1);
    ctrl.onClose();
  });

  test('a typed branch goes as branch_text', () async {
    final ctrl = await atContactStep();
    await ctrl.submitContact(name: 'Иванов Иван', branchText: ' Склад на Нефтезаводской ');
    expect(bodies['POST /api/identify/contact']!['branch_text'], 'Склад на Нефтезаводской');
    expect(bodies['POST /api/identify/contact']!.containsKey('branch_id'), isFalse);
    ctrl.onClose();
  });

  test('an answer "pending" still waits for a technician', () async {
    final ctrl = await atContactStep();
    contactAnswer = () => _json({'status': 'pending', 'glpi_contact_id': null});
    await ctrl.submitContact(phone: '+79131234567', branchId: 3);
    ctrl.stopPolling();
    expect(ctrl.step.value, SetupStep.waiting);
  });

  test('branches changed meanwhile → back to the INN', () async {
    final ctrl = await atContactStep();
    contactAnswer = () => _json({'detail': 'branch_not_in_company'}, 422);
    await ctrl.submitContact(phone: '+79131234567', branchId: 3);
    expect(ctrl.step.value, SetupStep.inn);
    expect(ctrl.branches, isEmpty);
  });

  test('a PC the service connected by GPO opens on the home screen', () async {
    status = () => _json({
          'status': 'confirmed', 'company_name': 'ООО Ромашка', 'branch_name': 'Центр', 'contact_missing': true,
          'consent': {'required': true, 'version': 1, 'url': 'https://yapomogu.com/pd', 'accepted_version': null},
        });
    final ctrl = make();

    await ctrl.loadPersistedState();

    expect(calls, contains('POST /api/device/p1/enroll'));
    expect(await AgentSecret.get(), 'secret-1');
    expect(ctrl.step.value, SetupStep.confirmed);
    expect(ctrl.companyName.value, 'ООО Ромашка');
    expect(ctrl.consentToAccept.value?.version, 1); // consent first …
    expect(ctrl.askContact, isTrue); // … then «Как к вам обращаться?»
    ctrl.onClose();
  });

  test('an unregistered PC stays on the INN screen', () async {
    final ctrl = make();
    await ctrl.loadPersistedState();
    expect(ctrl.step.value, SetupStep.inn);
  });

  test('saving the contact closes the prompt', () async {
    status = () => _json({'status': 'confirmed', 'contact_name': 'Петров Пётр', 'contact_missing': false});
    final ctrl = make();
    ctrl.step.value = SetupStep.confirmed;
    ctrl.contactMissing.value = true;

    final ok = await ctrl.saveContact(name: ' Петров Пётр ', phone: '+79131234567');

    expect(ok, isTrue);
    expect(bodies['POST /api/device/p1/contact'], {'name': 'Петров Пётр', 'phone': '+79131234567'});
    expect(ctrl.askContact, isFalse);
    expect(ctrl.contactName.value, 'Петров Пётр');
  });

  test('«Позже» is remembered', () async {
    final ctrl = make();
    ctrl.step.value = SetupStep.confirmed;
    ctrl.contactMissing.value = true;

    await ctrl.skipContact();

    expect(ctrl.askContact, isFalse);
    expect((await SharedPreferences.getInstance()).getBool('yp_contact_prompt_dismissed'), isTrue);
  });
}
