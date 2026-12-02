import 'dart:async';
import 'dart:math';
import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_hbb/yapomogu/bridge_client.dart';
import 'package:flutter_hbb/yapomogu/sse_client.dart';
import 'package:flutter_hbb/yapomogu/agent_controller.dart';

/// Each subscribe gets its own stream, so a test can close it and watch the reconnect.
class FakeSse extends SseClient {
  final streams = <StreamController<Map<String, dynamic>>>[];
  final pendingOpens = <void Function()?>[];
  bool opens = true;
  bool deferOpen = false; // the HTTP answer arrives later, via pendingOpens
  FakeSse() : super(baseUrl: 'http://test', httpClient: MockClient((_) async => http.Response('', 200)));

  @override
  Stream<Map<String, dynamic>> subscribe(String peerId, {void Function()? onOpen}) {
    final c = StreamController<Map<String, dynamic>>();
    streams.add(c);
    if (deferOpen) {
      pendingOpens.add(onOpen);
    } else if (opens) {
      onOpen?.call();
    }
    return c.stream;
  }
}

/// Bridge: /messages returns [missed], /tickets [], everything else 200 {}.
MockClient _bridge(List<Map<String, dynamic>> missed, List<String> paths) => MockClient((req) async {
      paths.add(req.url.path);
      final Object body = req.url.path.endsWith('/messages')
          ? missed
          : req.url.path.endsWith('/tickets') ? <Object>[] : <String, dynamic>{};
      return http.Response(jsonEncode(body), 200, headers: {'content-type': 'application/json'});
    });

AgentController _ctrl(FakeSse sse, {List<Map<String, dynamic>> missed = const [], List<String>? paths}) {
  SharedPreferences.setMockInitialValues({});
  final c = AgentController(
    bridgeClient: BridgeClient(baseUrl: 'http://test', httpClient: _bridge(missed, paths ?? [])),
    sseClient: sse,
    getPeerId: () async => 'p1',
    reconnectDelay: Duration.zero,
    reconnectJitter: Duration.zero,
  );
  c.peerId.value = 'p1';
  c.step.value = SetupStep.confirmed;
  return c;
}

Future<void> _settle() => Future.delayed(const Duration(milliseconds: 20));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('unread chat badge', () {
    test('counts technician messages while the chat is hidden and clears when opened', () async {
      final ctrl = _ctrl(FakeSse());
      ctrl.handleEvent({'type': 'message', 'id': 1, 'content': 'Здравствуйте'});
      ctrl.handleEvent({'type': 'message', 'id': 2, 'content': 'Подключаюсь'});
      expect(ctrl.unreadChat.value, 2);

      ctrl.setChatVisible(true);
      expect(ctrl.unreadChat.value, 0);
    });

    test('does not count messages read in the open chat', () async {
      final ctrl = _ctrl(FakeSse());
      ctrl.setChatVisible(true);
      ctrl.handleEvent({'type': 'message', 'id': 1, 'content': 'Здравствуйте'});
      expect(ctrl.unreadChat.value, 0);

      ctrl.setChatVisible(false);
      ctrl.handleEvent({'type': 'message', 'id': 2, 'content': 'Готово'});
      expect(ctrl.unreadChat.value, 1);
    });

    test('client messages and ticket notes are not unread', () async {
      final ctrl = _ctrl(FakeSse());
      await ctrl.sendMessage('Не печатает');
      ctrl.handleEvent({'type': 'ticket', 'created': true,
          'ticket': {'id': 5, 'title': 'Не печатает', 'status': 1, 'status_label': 'Новая', 'is_open': true}});
      expect(ctrl.unreadChat.value, 0);
    });
  });

  group('server connection', () {
    test('online once the event stream opens, offline when it ends, then reconnects', () async {
      final sse = FakeSse();
      final ctrl = _ctrl(sse);
      expect(ctrl.online.value, false);

      ctrl.connectSse();
      expect(ctrl.online.value, true);

      sse.opens = false;
      await sse.streams.last.close(); // bridge restarted: stream ends without an error
      await _settle();
      expect(ctrl.online.value, false);
      expect(sse.streams.length, 2, reason: 'reconnects after a clean end too');

      sse.opens = true;
      sse.streams.last.addError(Exception('refused'));
      await _settle();
      expect(sse.streams.length, 3);
      expect(ctrl.online.value, true);
      ctrl.onClose();
    });

    test('a stream answered after close or after a newer connect does not mark the agent online', () async {
      final sse = FakeSse()..deferOpen = true;
      final ctrl = _ctrl(sse);
      ctrl.connectSse();
      ctrl.connectSse(); // e.g. reconnect while the first request is still pending
      sse.pendingOpens.first?.call(); // the stale one answers
      expect(ctrl.online.value, false);

      sse.pendingOpens.last?.call();
      expect(ctrl.online.value, true);

      ctrl.online.value = false;
      ctrl.connectSse();
      ctrl.onClose();
      sse.pendingOpens.last?.call();
      expect(ctrl.online.value, false);
    });

    test('reloads tickets on every connect, since ticket events are not replayed', () async {
      final paths = <String>[];
      final ctrl = _ctrl(FakeSse(), paths: paths);
      ctrl.connectSse();
      await _settle();
      expect(paths, contains('/api/device/p1/tickets'));
      ctrl.onClose();
    });

    test('stops reconnecting after close', () async {
      final sse = FakeSse();
      final ctrl = _ctrl(sse);
      ctrl.connectSse();
      ctrl.onClose();
      await sse.streams.last.close();
      await _settle();
      expect(sse.streams.length, 1);
    });
  });

  group('reconnect spread', () {
    AgentController withJitter(double roll) => AgentController(
          bridgeClient: BridgeClient(baseUrl: 'http://test', httpClient: _bridge(const [], [])),
          sseClient: FakeSse(),
          getPeerId: () async => 'p1',
          reconnectDelay: const Duration(seconds: 5),
          reconnectJitter: const Duration(seconds: 55),
          random: _FixedRandom(roll),
        );

    test('waits the base delay plus a random share of the jitter', () {
      expect(withJitter(0).nextReconnectDelay(), const Duration(seconds: 5));
      expect(withJitter(0.5).nextReconnectDelay(), const Duration(milliseconds: 32500));
      expect(withJitter(0.99).nextReconnectDelay(), const Duration(milliseconds: 59450));
    });
  });

  group('messages sent while the agent was offline', () {
    test('are fetched on connect, acked and counted as unread', () async {
      final paths = <String>[];
      final ctrl = _ctrl(FakeSse(), missed: [
        {'id': 7, 'content': 'Перезагрузите ПК', 'created_at': '2026-12-02T10:00:00'},
      ], paths: paths);

      ctrl.connectSse();
      await _settle();

      expect(ctrl.messages.map((m) => m.content), ['Перезагрузите ПК']);
      expect(ctrl.messages.single.isOutgoing, true);
      expect(ctrl.unreadChat.value, 1);
      expect(paths, contains('/api/device/p1/ack'));
      ctrl.onClose();
    });

    test('are placed in id order, before newer messages that arrived live first', () async {
      final ctrl = _ctrl(FakeSse(), missed: [
        {'id': 7, 'content': 'Перезагрузите ПК', 'created_at': '2026-12-02T10:00:00'},
      ]);
      ctrl.handleEvent({'type': 'message', 'id': 9, 'content': 'Получилось?'});
      ctrl.connectSse();
      await _settle();

      expect(ctrl.messages.map((m) => m.id), [7, 9]);
      ctrl.onClose();
    });

    test('are not shown twice when the same message also arrives live', () async {
      final ctrl = _ctrl(FakeSse(), missed: [
        {'id': 7, 'content': 'Перезагрузите ПК', 'created_at': '2026-12-02T10:00:00'},
      ]);
      ctrl.connectSse();
      await _settle();
      ctrl.handleEvent({'type': 'message', 'id': 7, 'content': 'Перезагрузите ПК'});

      expect(ctrl.messages, hasLength(1));
      expect(ctrl.unreadChat.value, 1);
      ctrl.onClose();
    });
  });

  group('SseClient', () {
    test('calls onOpen and yields data lines', () async {
      final client = SseClient(baseUrl: 'http://test', httpClient: MockClient.streaming((req, _) async =>
          http.StreamedResponse(Stream.value(utf8.encode(': keepalive\n\ndata: {"id": 1}\n\n')), 200)));
      var opened = false;
      final events = await client.subscribe('p1', onOpen: () => opened = true).toList();
      expect(opened, true);
      expect(events, [{'id': 1}]);
    });

    test('fails on an error status instead of looking connected', () async {
      final client = SseClient(baseUrl: 'http://test', httpClient: MockClient.streaming((req, _) async =>
          http.StreamedResponse(const Stream.empty(), 502)));
      var opened = false;
      await expectLater(client.subscribe('p1', onOpen: () => opened = true).toList(), throwsA(anything));
      expect(opened, false);
    });

    test('fails when the stream goes silent past the idle timeout', () async {
      final silent = StreamController<List<int>>();
      final client = SseClient(baseUrl: 'http://test', idleTimeout: const Duration(milliseconds: 30),
          httpClient: MockClient.streaming((req, _) async => http.StreamedResponse(silent.stream, 200)));
      await expectLater(client.subscribe('p1').toList(), throwsA(isA<TimeoutException>()));
      await silent.close();
    });
  });
}

class _FixedRandom implements Random {
  final double value;
  _FixedRandom(this.value);
  @override
  double nextDouble() => value;
  @override
  int nextInt(int max) => (value * max).floor();
  @override
  bool nextBool() => value >= .5;
}
