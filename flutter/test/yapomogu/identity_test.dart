import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_hbb/yapomogu/bridge_client.dart';
import 'package:flutter_hbb/yapomogu/sse_client.dart';
import 'package:flutter_hbb/yapomogu/agent_controller.dart';

const _confirmed = {
  'status': 'confirmed', 'glpi_contact_id': 848, 'contact_name': 'Иванов Иван',
  'company_name': 'ООО Ромашка', 'branch_name': 'Ленина, 12',
};

AgentController _ctrl(http.Client c) => AgentController(
      bridgeClient: BridgeClient(baseUrl: 'http://test', httpClient: c),
      sseClient: SseClient(baseUrl: 'http://test', httpClient: c),
      getPeerId: () async => 'p1',
    );

MockClient _bridge() => MockClient((req) async {
      final body = req.url.path.startsWith('/api/device/status/') ? _confirmed : <Object>[];
      return http.Response(jsonEncode(body), 200, headers: {'content-type': 'application/json'});
    });

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('DeviceStatus reads the names the bridge sends for a confirmed device', () {
    final s = DeviceStatus.fromJson(_confirmed);
    expect(s.contactName, 'Иванов Иван');
    expect(s.companyName, 'ООО Ромашка');
    expect(s.branchName, 'Ленина, 12');
    expect(DeviceStatus.fromJson({'status': 'pending'}).contactName, '');
  });

  test('confirmation stores the client, company and branch names', () async {
    SharedPreferences.setMockInitialValues({});
    final ctrl = _ctrl(_bridge());
    ctrl.peerId.value = 'p1';
    await ctrl.applyStatus(DeviceStatus.fromJson(_confirmed));
    expect(ctrl.contactName.value, 'Иванов Иван');
    expect(ctrl.companyName.value, 'ООО Ромашка');
    expect(ctrl.branchName.value, 'Ленина, 12');
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('yp_contact_name'), 'Иванов Иван');
    expect(prefs.getString('yp_branch_name'), 'Ленина, 12');
    ctrl.onClose();
  });

  test('an agent confirmed before this version picks the names up on start', () async {
    SharedPreferences.setMockInitialValues({'yp_step': 'confirmed', 'yp_company': 'ООО Ромашка'});
    final ctrl = _ctrl(_bridge());
    ctrl.peerId.value = 'p1';
    await ctrl.refreshIdentity();
    expect(ctrl.contactName.value, 'Иванов Иван');
    ctrl.onClose();
  });

  test('a failed refresh keeps what was saved', () async {
    SharedPreferences.setMockInitialValues({});
    final ctrl = _ctrl(MockClient((_) async => http.Response('down', 502)));
    ctrl.peerId.value = 'p1';
    ctrl.contactName.value = 'Петрова Анна';
    await ctrl.refreshIdentity();
    expect(ctrl.contactName.value, 'Петрова Анна');
  });

  group('greetingName', () {
    test('takes the given name from "Фамилия Имя" and "Фамилия Имя Отчество"', () {
      expect(greetingName('Иванов Иван'), 'Иван');
      expect(greetingName('Иванов Иван Петрович'), 'Иван Петрович');
    });
    test('a single word is used as is', () => expect(greetingName('Анна'), 'Анна'));
    test('no name, or a phone number, gives no greeting name', () {
      expect(greetingName(''), '');
      expect(greetingName('  '), '');
      expect(greetingName('+7 913 000-00-00'), '');
    });
  });
}
