// Task 41: fixes before the pilot — chat delivery status, chat while waiting, the rejected screen,
// technician-reply notifications.
import 'dart:async';
import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_hbb/yapomogu/bridge_client.dart';
import 'package:flutter_hbb/yapomogu/sse_client.dart';
import 'package:flutter_hbb/yapomogu/agent_controller.dart';

class FakeSse extends SseClient {
  final streams = <StreamController<Map<String, dynamic>>>[];
  FakeSse() : super(baseUrl: 'http://test', httpClient: MockClient((_) async => http.Response('', 200)));

  @override
  Stream<Map<String, dynamic>> subscribe(String peerId, {void Function()? onOpen}) {
    final c = StreamController<Map<String, dynamic>>();
    streams.add(c);
    onOpen?.call();
    return c.stream;
  }
}

http.Response _json(Object body, [int status = 200]) =>
    http.Response.bytes(utf8.encode(jsonEncode(body)), status, headers: {'content-type': 'application/json'});

/// [handler] answers by path; anything it leaves null is 200 {} (or [] for list endpoints).
AgentController _ctrl(http.Response? Function(http.Request req) handler,
    {FakeSse? sse, List<String>? paths, Map<String, Object> prefs = const {}, List<ChatAttention>? attention}) {
  SharedPreferences.setMockInitialValues(prefs);
  final c = AgentController(
    bridgeClient: BridgeClient(baseUrl: 'http://test', httpClient: MockClient((req) async {
      paths?.add('${req.method} ${req.url.path}');
      final r = handler(req);
      if (r != null) return r;
      final p = req.url.path;
      return _json(p.endsWith('/messages') || p.endsWith('/tickets') ? <Object>[] : <String, dynamic>{});
    })),
    sseClient: sse ?? FakeSse(),
    getPeerId: () async => 'p1',
    reconnectDelay: Duration.zero,
    reconnectJitter: Duration.zero,
    onAttention: attention?.add,
  );
  c.peerId.value = 'p1';
  return c;
}

Future<void> _settle() => Future.delayed(const Duration(milliseconds: 20));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('1. a chat message that did not go is not lost silently', () {
    test('sent: the bubble is marked sent', () async {
      final c = _ctrl((_) => null);
      await _settle();
      expect(await c.sendMessage('Привет'), isTrue);
      expect(c.messages.single.content, 'Привет');
      expect(c.messages.single.sendState, SendState.sent);
    });

    test('the bridge fails: the bubble keeps the text, is marked failed, no exception', () async {
      final c = _ctrl((req) => req.url.path.endsWith('/message') ? _json({'detail': 'boom'}, 500) : null);
      await _settle();
      expect(await c.sendMessage('Не печатает принтер'), isFalse);
      expect(c.messages.single.content, 'Не печатает принтер');
      expect(c.messages.single.sendState, SendState.failed);
    });

    test('offline (the request throws): failed too', () async {
      SharedPreferences.setMockInitialValues({});
      final c = AgentController(
        bridgeClient: BridgeClient(baseUrl: 'http://test', httpClient: MockClient((req) async {
          throw http.ClientException('no network');
        })),
        sseClient: FakeSse(),
        getPeerId: () async => 'p1',
      );
      c.peerId.value = 'p1';
      await _settle();
      expect(await c.sendMessage('Привет'), isFalse);
      expect(c.messages.single.sendState, SendState.failed);
    });

    test('while the request runs the bubble says "sending"', () async {
      final gate = Completer<void>();
      SharedPreferences.setMockInitialValues({});
      final c = AgentController(
        bridgeClient: BridgeClient(baseUrl: 'http://test', httpClient: MockClient((req) async {
          if (req.url.path.endsWith('/message')) await gate.future;
          return _json(<String, dynamic>{});
        })),
        sseClient: FakeSse(),
        getPeerId: () async => 'p1',
      );
      c.peerId.value = 'p1';
      await _settle();
      final sending = c.sendMessage('Привет');
      await _settle();
      expect(c.messages.single.sendState, SendState.sending);
      gate.complete();
      await sending;
      expect(c.messages.single.sendState, SendState.sent);
    });

    test('«Повторить» sends the same text again and keeps the bubble in its place', () async {
      var fail = true;
      final sent = <String>[];
      final c = _ctrl((req) {
        if (!req.url.path.endsWith('/message')) return null;
        sent.add(jsonDecode(req.body)['content'] as String);
        return fail ? _json({'detail': 'boom'}, 502) : null;
      });
      await _settle();
      await c.sendMessage('Первое');
      c.messages.add(ChatMessage(id: 7, content: 'Ответ техника', isOutgoing: true, time: '10:00'));
      fail = false;
      expect(await c.retryMessage(c.messages.first), isTrue);
      expect(sent, ['Первое', 'Первое']);
      expect(c.messages.map((m) => m.content), ['Первое', 'Ответ техника']);
      expect(c.messages.first.sendState, SendState.sent);
    });

    test('a technician message is never "sending"', () {
      expect(ChatMessage(content: 'x', isOutgoing: true, time: '').sendState, SendState.sent);
    });
  });

  group('2. «Написать в IT прямо сейчас» while waiting for confirmation', () {
    test('the chat opens without leaving the waiting step, events stream and polling go on', () async {
      final sse = FakeSse();
      final paths = <String>[];
      final c = _ctrl((req) => req.url.path.contains('/status/') ? _json({'status': 'pending'}) : null,
          sse: sse, paths: paths);
      c.step.value = SetupStep.waiting;
      await _settle();
      c.startPolling();
      await _settle();
      c.openWaitingChat();
      await _settle();
      expect(c.step.value, SetupStep.waiting); // not a fake "confirmed"
      expect(c.waitingChatOpen.value, isTrue);
      expect(sse.streams, isNotEmpty);
      expect(c.online.value, isTrue);
      expect(c.isPolling, isTrue);
      sse.streams.last.add({'id': 5, 'content': 'Здравствуйте, чем помочь?'});
      await _settle();
      expect(c.messages.map((m) => m.content), contains('Здравствуйте, чем помочь?'));
      c.onClose();
    });

    test('a waiting PC listens for technician replies after a restart too', () async {
      final sse = FakeSse();
      final c = _ctrl((req) => req.url.path.contains('/status/') ? _json({'status': 'pending'}) : null,
          sse: sse, prefs: {'yp_step': 'waiting', 'yp_entity_id': 5});
      await c.loadPersistedState();
      expect(c.step.value, SetupStep.waiting);
      expect(sse.streams, isNotEmpty);
      c.onClose();
    });

    test('the stream drops while waiting: it reconnects', () async {
      final sse = FakeSse();
      final c = _ctrl((req) => req.url.path.contains('/status/') ? _json({'status': 'pending'}) : null, sse: sse);
      c.step.value = SetupStep.waiting;
      c.openWaitingChat();
      await _settle();
      final before = sse.streams.length;
      await sse.streams.last.close();
      await _settle();
      expect(sse.streams.length, before + 1);
      c.onClose();
    });

    test('confirmation arrives while chatting: home page, messages kept, chat flag cleared', () async {
      var status = 'pending';
      final c = _ctrl((req) => req.url.path.contains('/status/') ? _json({'status': status}) : null);
      c.step.value = SetupStep.waiting;
      c.openWaitingChat();
      await _settle();
      await c.sendMessage('Не работает интернет');
      status = 'confirmed';
      await c.pollNow();
      expect(c.step.value, SetupStep.confirmed);
      expect(c.waitingChatOpen.value, isFalse);
      expect(c.messages.map((m) => m.content), contains('Не работает интернет'));
      c.onClose();
    });

    test('«Назад» closes the chat and keeps waiting', () async {
      final c = _ctrl((req) => req.url.path.contains('/status/') ? _json({'status': 'pending'}) : null);
      c.step.value = SetupStep.waiting;
      c.openWaitingChat();
      c.closeWaitingChat();
      expect(c.waitingChatOpen.value, isFalse);
      expect(c.step.value, SetupStep.waiting);
      c.onClose();
    });
  });

  group('6. notification of a technician reply when the chat is not on screen', () {
    test('a technician message off screen asks for attention; on screen it does not', () async {
      final asked = <ChatAttention>[];
      final c = _ctrl((_) => null, attention: asked);
      c.step.value = SetupStep.confirmed;
      c.handleEvent({'id': 1, 'content': 'Перезагрузите, пожалуйста, компьютер'});
      expect(asked, hasLength(1));
      expect(asked.single.kind, AttentionKind.message);
      expect(asked.single.text, 'Перезагрузите, пожалуйста, компьютер');
      c.setChatVisible(true);
      c.handleEvent({'id': 2, 'content': 'Спасибо'});
      expect(asked, hasLength(1));
    });

    test('«Проблема решена?» off screen asks for attention', () async {
      final asked = <ChatAttention>[];
      final c = _ctrl((_) => null, attention: asked);
      c.onTicketEvent(AgentTicket.fromJson({
        'id': 12, 'title': 'Принтер', 'status': 5, 'status_label': 'Решена', 'date': '2026-12-23 10:00:00',
        'technician': 'Иван', 'is_open': false,
      }));
      expect(asked.single.kind, AttentionKind.solved);
      expect(asked.single.text, contains('#12'));
    });

    test('a ticket note (taken in work) does not pop up a notification', () async {
      final asked = <ChatAttention>[];
      final c = _ctrl((_) => null, attention: asked);
      c.onTicketEvent(AgentTicket.fromJson({
        'id': 12, 'title': 'Принтер', 'status': 2, 'status_label': 'В работе', 'date': '2026-12-23 10:00:00',
        'technician': 'Иван', 'is_open': true,
      }));
      expect(asked, isEmpty);
    });

    test('a click while waiting does not leave a request for the home page of later', () {
      final c = _ctrl((_) => null);
      c.step.value = SetupStep.waiting;
      c.requestOpenChat();
      expect(c.chatRequested.value, isFalse);
      c.onClose();
    });

    test('a click on the notification asks the window for the chat', () {
      final c = _ctrl((_) => null);
      c.step.value = SetupStep.confirmed;
      c.requestOpenChat();
      expect(c.chatRequested.value, isTrue);
    });

    test('a click while waiting opens the waiting chat', () {
      final c = _ctrl((_) => null);
      c.step.value = SetupStep.waiting;
      c.requestOpenChat();
      expect(c.waitingChatOpen.value, isTrue);
      c.onClose();
    });
  });

  group('7. «Устройство отклонено» is not a dead end', () {
    test('the rejected step keeps checking the status: a technician confirmed it after all', () async {
      var status = 'rejected';
      final c = _ctrl((req) => req.url.path.contains('/status/') ? _json({'status': status}) : null);
      c.step.value = SetupStep.waiting;
      await c.pollNow();
      expect(c.step.value, SetupStep.rejected);
      expect(c.isPolling, isTrue); // still checking, slowly
      status = 'confirmed';
      await c.pollNow();
      expect(c.step.value, SetupStep.confirmed);
      c.onClose();
    });

    test('rejected and then sent back to pending (re-registered): the waiting screen', () async {
      var status = 'rejected';
      final c = _ctrl((req) => req.url.path.contains('/status/') ? _json({'status': status}) : null);
      c.step.value = SetupStep.rejected;
      status = 'pending';
      await c.pollNow();
      expect(c.step.value, SetupStep.waiting);
      c.onClose();
    });

    test('a rejected PC whose registration was reset starts over from the INN', () async {
      final c = _ctrl((req) =>
          req.url.path.contains('/status/') ? _json({'detail': 'device_not_found'}, 404) : null);
      c.step.value = SetupStep.rejected;
      await c.pollNow();
      expect(c.step.value, SetupStep.inn);
      c.onClose();
    });

    test('«Попробовать снова» goes back to the INN screen and stops checking', () async {
      final c = _ctrl((req) => req.url.path.contains('/status/') ? _json({'status': 'rejected'}) : null,
          prefs: {'yp_step': 'rejected', 'yp_company': 'ООО Рога', 'yp_entity_id': 5});
      await c.loadPersistedState();
      await _settle();
      expect(c.step.value, SetupStep.rejected);
      expect(c.isPolling, isTrue); // restarted on the rejected screen: checks too
      await c.retryAfterRejection();
      expect(c.step.value, SetupStep.inn);
      expect(c.isPolling, isFalse);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('yp_step'), 'inn');
      c.onClose();
    });

    test('a rejected connection request sent again: the rejected screen, not «отправлена»', () async {
      final c = _ctrl((req) => req.url.path.endsWith('/new-company')
          ? _json({'status': 'rejected'})
          : req.url.path.contains('/status/') ? _json({'status': 'rejected'}) : null);
      c.newCompanyInn.value = '5500000000';
      await c.submitNewCompany(name: 'Иванов Иван', phone: '+79130000000');
      expect(c.step.value, SetupStep.rejected);
      c.onClose();
    });

    test('a status answer still on its way does not undo «Попробовать снова»', () async {
      final gate = Completer<void>();
      SharedPreferences.setMockInitialValues({});
      final c = AgentController(
        bridgeClient: BridgeClient(baseUrl: 'http://test', httpClient: MockClient((req) async {
          if (req.url.path.contains('/status/')) {
            await gate.future;
            return _json({'status': 'rejected'});
          }
          return _json(<String, dynamic>{});
        })),
        sseClient: FakeSse(),
        getPeerId: () async => 'p1',
      );
      c.peerId.value = 'p1';
      c.step.value = SetupStep.rejected;
      c.startPolling();
      await _settle();
      await c.retryAfterRejection();
      gate.complete();
      await _settle();
      expect(c.step.value, SetupStep.inn);
      expect(c.isPolling, isFalse);
      c.onClose();
    });

    test('re-registered within minutes of the rejection: the bridge says rejected, the screen says why', () async {
      final c = _ctrl((req) => req.url.path.endsWith('/identify/contact')
          ? _json({'status': 'rejected', 'glpi_contact_id': null})
          : req.url.path.contains('/status/') ? _json({'status': 'rejected'}) : null);
      c.entityId.value = 5;
      await c.submitContact(name: 'Иванов Иван');
      expect(c.step.value, SetupStep.rejected);
      expect(c.error.value, contains('10 минут'));
      c.onClose();
    });

    test('sent back to the queue from the rejected screen: hardware reports start', () async {
      var status = 'rejected';
      var reported = 0;
      SharedPreferences.setMockInitialValues({});
      final c = AgentController(
        bridgeClient: BridgeClient(baseUrl: 'http://test', httpClient: MockClient((req) async {
          if (req.url.path.endsWith('/sysinfo')) reported++;
          if (req.url.path.contains('/status/')) return _json({'status': status});
          return _json(<String, dynamic>{});
        })),
        sseClient: FakeSse(),
        getPeerId: () async => 'p1',
        collectSysinfo: () async => {'hostname': 'PC'},
      );
      c.peerId.value = 'p1';
      c.step.value = SetupStep.rejected;
      status = 'pending';
      await c.pollNow();
      await _settle();
      expect(c.step.value, SetupStep.waiting);
      expect(reported, greaterThan(0));
      c.onClose();
    });

    test('the check of a rejected PC is rare: every 10 minutes', () {
      expect(AgentController.rejectedPollInterval, const Duration(minutes: 10));
    });
  });
}
