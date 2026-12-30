import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_hbb/yapomogu/bridge_client.dart';
import 'package:flutter_hbb/yapomogu/sse_client.dart';
import 'package:flutter_hbb/yapomogu/agent_controller.dart';

// «Сбросить регистрацию» in the panel: the bridge forgets the PC (the RustDesk ID survives a
// reinstall) and the agent starts over from the INN screen.

AgentController _ctrl(http.Client c) => AgentController(
      bridgeClient: BridgeClient(baseUrl: 'http://test', httpClient: c),
      sseClient: SseClient(baseUrl: 'http://test', httpClient: c),
      getPeerId: () async => 'p1',
    );

http.Response _json(Object body, int code) =>
    http.Response(jsonEncode(body), code, headers: {'content-type': 'application/json'});

MockClient _forgotten() => MockClient((req) async {
      if (req.url.path.startsWith('/api/device/status/')) return _json({'detail': 'device_not_found'}, 404);
      if (req.url.path == '/api/consent') return _json({'required': false, 'version': 1, 'url': ''}, 200);
      return _json(<Object>[], 200);
    });

const _saved = {
  'yp_step': 'confirmed', 'yp_company': 'ООО Ромашка', 'yp_entity_id': 7,
  'yp_contact_name': 'Елгин Кирилл', 'yp_branch_name': 'Ленина, 12', 'yp_agent_secret': 'old-secret',
};

Future<void> _expectStartedOver(AgentController ctrl) async {
  expect(ctrl.step.value, SetupStep.inn);
  expect(ctrl.contactName.value, '');
  expect(ctrl.companyName.value, '');
  final prefs = await SharedPreferences.getInstance();
  expect(prefs.getString('yp_step'), isNull);
  expect(prefs.getString('yp_contact_name'), isNull);
  expect(prefs.getString('yp_agent_secret'), isNull);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a confirmed agent the bridge no longer knows starts over on refresh', () async {
    SharedPreferences.setMockInitialValues(Map.of(_saved));
    final ctrl = _ctrl(_forgotten());
    ctrl.peerId.value = 'p1';
    ctrl.step.value = SetupStep.confirmed;
    ctrl.contactName.value = 'Елгин Кирилл';
    ctrl.companyName.value = 'ООО Ромашка';
    await ctrl.refreshIdentity();
    await _expectStartedOver(ctrl);
    ctrl.onClose();
  });

  test('the registration_reset event starts over at once', () async {
    SharedPreferences.setMockInitialValues(Map.of(_saved));
    final ctrl = _ctrl(_forgotten());
    ctrl.peerId.value = 'p1';
    ctrl.step.value = SetupStep.confirmed;
    ctrl.contactName.value = 'Елгин Кирилл';
    ctrl.handleEvent({'type': 'registration_reset'});
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
    await _expectStartedOver(ctrl);
    expect(ctrl.messages, isEmpty); // not shown as an empty technician message
    ctrl.onClose();
  });

  test('access_changed re-reads the access state at once and is not a chat message', () async {
    SharedPreferences.setMockInitialValues(Map.of(_saved));
    final ctrl = _ctrl(_forgotten());
    var checks = 0;
    ctrl.checkAccessNow = () => checks++;
    ctrl.handleEvent({'type': 'access_changed'});
    expect(checks, 1);
    expect(ctrl.messages, isEmpty);
    ctrl.onClose();
  });

  test('other errors and an offline bridge keep the registration', () async {
    SharedPreferences.setMockInitialValues(Map.of(_saved));
    final ctrl = _ctrl(MockClient((_) async => _json({'detail': 'glpi_unavailable'}, 503)));
    ctrl.peerId.value = 'p1';
    ctrl.step.value = SetupStep.confirmed;
    ctrl.contactName.value = 'Елгин Кирилл';
    await ctrl.refreshIdentity();
    expect(ctrl.step.value, SetupStep.confirmed);
    expect(ctrl.contactName.value, 'Елгин Кирилл');
    ctrl.onClose();
  });

  test('only device_not_found means the registration was reset', () {
    expect(AgentController.isRegistrationForgotten(BridgeException(404, 'device_not_found')), isTrue);
    expect(AgentController.isRegistrationForgotten(BridgeException(404, 'Not Found')), isFalse);
    expect(AgentController.isRegistrationForgotten(BridgeException(500, 'device_not_found')), isFalse);
  });
}
