import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_hbb/yapomogu/bridge_client.dart';
import 'package:flutter_hbb/yapomogu/sse_client.dart';
import 'package:flutter_hbb/yapomogu/agent_controller.dart';

Map<String, dynamic> _ticket(int id, int status) => {
      'id': id, 'title': 'Принтер', 'status': status, 'status_label': '', 'date': '', 'technician': '', 'is_open': true,
    };

/// Variant A: the chat shows which ticket the next message joins, and «Новая заявка» starts another one.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('BridgeClient current ticket', () {
    test('parses the open ticket and null', () async {
      Map<String, dynamic>? answer = {'id': 16544, 'title': 'Не печатает'};
      final client = BridgeClient(baseUrl: 'http://test', httpClient: MockClient((req) async {
        expect(req.url.path, '/api/device/p1/current-ticket');
        return http.Response.bytes(utf8.encode(jsonEncode({'ticket': answer})), 200);
      }));
      final t = await client.currentTicket('p1');
      expect(t!.id, 16544);
      expect(t.title, 'Не печатает');
      answer = null;
      expect(await client.currentTicket('p1'), isNull);
    });

    test('startNewTicket posts to ticket/new', () async {
      late http.Request seen;
      final client = BridgeClient(baseUrl: 'http://test', httpClient: MockClient((req) async {
        seen = req;
        return http.Response(jsonEncode({'previous': 16544}), 200);
      }));
      await client.startNewTicket('p1');
      expect(seen.method, 'POST');
      expect(seen.url.path, '/api/device/p1/ticket/new');
    });
  });

  group('AgentController current ticket', () {
    late List<http.Request> sent;
    Map<String, dynamic>? current;
    var failNew = false;

    AgentController make() {
      SharedPreferences.setMockInitialValues({});
      sent = [];
      current = null;
      failNew = false;
      final http.Client mock = MockClient((req) async {
        sent.add(req);
        if (req.url.path.endsWith('/current-ticket')) {
          return http.Response.bytes(utf8.encode(jsonEncode({'ticket': current})), 200);
        }
        if (req.url.path.endsWith('/ticket/new') && failNew) return http.Response('{"detail":"x"}', 500);
        return http.Response(jsonEncode({'ok': true}), 200);
      });
      return AgentController(
        bridgeClient: BridgeClient(baseUrl: 'http://test', httpClient: mock),
        sseClient: SseClient(baseUrl: 'http://test', httpClient: mock),
        getPeerId: () async => 'p1',
      );
    }

    test('refreshCurrentTicket loads the open ticket', () async {
      final ctrl = make();
      await Future.delayed(Duration.zero);
      current = {'id': 16544, 'title': 'Не печатает'};
      await ctrl.refreshCurrentTicket();
      expect(ctrl.currentTicket.value!.id, 16544);
    });

    test('a created ticket becomes current, solving it clears the strip', () async {
      final ctrl = make();
      await Future.delayed(Duration.zero);
      ctrl.handleEvent({'type': 'ticket', 'created': true, 'ticket': _ticket(601, 1)});
      expect(ctrl.currentTicket.value!.id, 601);
      expect(ctrl.currentTicket.value!.title, 'Принтер');
      ctrl.handleEvent({'type': 'ticket', 'ticket': _ticket(601, 2)});
      expect(ctrl.currentTicket.value!.id, 601);
      ctrl.handleEvent({'type': 'ticket', 'ticket': _ticket(601, 5)});
      expect(ctrl.currentTicket.value, isNull);
    });

    test('another ticket solved keeps the current one', () async {
      final ctrl = make();
      await Future.delayed(Duration.zero);
      ctrl.handleEvent({'type': 'ticket', 'created': true, 'ticket': _ticket(601, 1)});
      ctrl.handleEvent({'type': 'ticket', 'ticket': _ticket(400, 6)});
      expect(ctrl.currentTicket.value!.id, 601);
    });

    test('a reopened ticket is asked for again', () async {
      final ctrl = make();
      await Future.delayed(Duration.zero);
      current = {'id': 601, 'title': 'Принтер'};
      ctrl.handleEvent({'type': 'ticket', 'ticket': _ticket(601, 2)});
      await Future.delayed(Duration.zero);
      await Future.delayed(Duration.zero);
      expect(ctrl.currentTicket.value!.id, 601);
    });

    test('«Новая заявка» tells the bridge and clears the strip', () async {
      final ctrl = make();
      await Future.delayed(Duration.zero);
      ctrl.handleEvent({'type': 'ticket', 'created': true, 'ticket': _ticket(601, 1)});
      expect(await ctrl.startNewTicket(), isTrue);
      expect(sent.last.url.path, '/api/device/p1/ticket/new');
      expect(ctrl.currentTicket.value, isNull);
      expect(ctrl.messages.single.content, contains('новый вопрос'));
    });

    test('a failed «Новая заявка» keeps the current ticket', () async {
      final ctrl = make();
      await Future.delayed(Duration.zero);
      ctrl.handleEvent({'type': 'ticket', 'created': true, 'ticket': _ticket(601, 1)});
      failNew = true;
      expect(await ctrl.startNewTicket(), isFalse);
      expect(ctrl.currentTicket.value!.id, 601);
    });
  });
}
