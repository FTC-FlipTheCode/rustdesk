import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_hbb/yapomogu/agent_controller.dart';
import 'package:flutter_hbb/yapomogu/bridge_client.dart';
import 'package:flutter_hbb/yapomogu/sse_client.dart';

// Task 43: one chat kept on the bridge, «История» of every question, the intake assistant's questions.

Map<String, dynamic> _ticket(int id, int status, {String title = 'Принтер', String technician = 'Иван Петров'}) => {
      'id': id, 'title': title, 'status': status, 'status_label': '', 'date': '2026-12-23 10:14:00',
      'technician': technician, 'rating': null, 'is_open': status < 6,
    };

Map<String, dynamic> _msg(int id, String sender, String content, {int? ticket, List<String> options = const [],
        String kind = 'text'}) =>
    {'id': id, 'sender': sender, 'kind': kind, 'content': content, 'ticket_id': ticket, 'options': options,
     'created_at': '2026-12-23T07:14:00'};

http.Response _json(Object body, [int status = 200]) =>
    http.Response.bytes(utf8.encode(jsonEncode(body)), status, headers: {'content-type': 'application/json'});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('BridgeClient', () {
    test('getChat parses the question, its messages and quick replies', () async {
      final client = BridgeClient(baseUrl: 'http://test', httpClient: MockClient((req) async {
        expect(req.url.path, '/api/device/p1/chat');
        return _json({'ticket': _ticket(501, 2), 'draft': false, 'more': true, 'messages': [
          _msg(1, 'client', 'Не печатает', ticket: 501),
          _msg(2, 'assistant', 'Что видно?', ticket: 501, options: ['Лампочка', 'Ничего']),
        ]});
      }));
      final chat = await client.getChat('p1');
      expect(chat.ticket!.id, 501);
      expect(chat.more, isTrue);
      expect(chat.messages.map((m) => m.sender), ['client', 'assistant']);
      expect(chat.messages.last.options, ['Лампочка', 'Ничего']);
      expect(chat.messages.first.ticketId, 501);
    });

    test('an old bridge message has no sender: it is the technician', () {
      final m = AgentMessage.fromJson({'id': 7, 'content': 'Перезагрузите', 'created_at': '2026-12-02T10:00:00'});
      expect(m.sender, 'technician');
      expect(m.options, isEmpty);
      expect(m.ticketId, isNull);
    });

    test('bridge time is UTC', () {
      final m = AgentMessage.fromJson(_msg(1, 'client', 'x'));
      expect(m.localTime, DateTime.utc(2026, 12, 23, 7, 14).toLocal());
    });

    test('ticket history asks for the page before the oldest shown id', () async {
      late Uri seen;
      final client = BridgeClient(baseUrl: 'http://test', httpClient: MockClient((req) async {
        seen = req.url;
        return _json({'messages': [_msg(3, 'technician', 'Готово', ticket: 400)], 'more': false});
      }));
      final page = await client.getTicketMessages('p1', 400, before: 10, limit: 20);
      expect(seen.path, '/api/device/p1/tickets/400/messages');
      expect(seen.queryParameters, {'limit': '20', 'before': '10'});
      expect(page.messages.single.content, 'Готово');
      expect(page.more, isFalse);
    });

    test('continueTicket posts and returns the chat', () async {
      late http.Request seen;
      final client = BridgeClient(baseUrl: 'http://test', httpClient: MockClient((req) async {
        seen = req;
        return _json({'ticket': _ticket(400, 2, title: 'Почта'), 'draft': false, 'messages': [], 'more': false});
      }));
      final chat = await client.continueTicket('p1', 400);
      expect(seen.method, 'POST');
      expect(seen.url.path, '/api/device/p1/tickets/400/continue');
      expect(chat.ticket!.title, 'Почта');
    });
  });

  test('chatTime: today only the time, another day with the date', () {
    final now = DateTime(2026, 12, 23, 12);
    expect(chatTime(DateTime(2026, 12, 23, 9, 5), now: now), '09:05');
    expect(chatTime(DateTime(2026, 12, 18, 9, 5), now: now), '18.12 09:05');
    expect(chatTime(null), '');
  });

  group('AgentController chat', () {
    late List<http.Request> sent;
    late Map<String, dynamic>? chat; // null — an older bridge without /chat

    AgentController make() {
      SharedPreferences.setMockInitialValues({});
      sent = [];
      chat = {'ticket': null, 'draft': false, 'messages': [], 'more': false};
      final http.Client mock = MockClient((req) async {
        sent.add(req);
        final path = req.url.path;
        if (path.endsWith('/chat')) return chat == null ? _json({'detail': 'Not Found'}, 404) : _json(chat!);
        if (path.endsWith('/continue')) return _json({'ticket': _ticket(400, 2, title: 'Почта'), 'draft': false,
            'messages': [_msg(30, 'client', 'Не уходит почта', ticket: 400)], 'more': false});
        if (path.endsWith('/messages') || path.endsWith('/tickets')) return _json(<Object>[]);
        if (path.endsWith('/current-ticket')) return _json({'ticket': {'id': 77, 'title': 'Старое'}});
        return _json({'ok': true});
      });
      final c = AgentController(
        bridgeClient: BridgeClient(baseUrl: 'http://test', httpClient: mock),
        sseClient: SseClient(baseUrl: 'http://test', httpClient: mock),
        getPeerId: () async => 'p1',
      );
      c.peerId.value = 'p1';
      return c;
    }

    test('the chat survives a restart: loaded from the bridge', () async {
      final ctrl = make();
      chat = {'ticket': _ticket(501, 2), 'draft': false, 'more': false, 'messages': [
        _msg(1, 'client', 'Не печатает', ticket: 501),
        _msg(2, 'system', 'Передали в IT-отдел', ticket: 501),
        _msg(3, 'technician', 'Проверьте бумагу', ticket: 501),
        _msg(4, 'client', '[Снимок экрана]', ticket: 501, kind: 'screenshot'),
      ]};
      expect(await ctrl.loadChat(), isTrue);
      expect(ctrl.messages.map((m) => m.kind), [ChatKind.text, ChatKind.note, ChatKind.text, ChatKind.text]);
      expect(ctrl.messages.map((m) => m.isOutgoing), [false, true, true, false]);
      expect(ctrl.messages.last.screenshot, isTrue);
      expect(ctrl.messages.last.content, 'Снимок экрана');
      expect(ctrl.chatTicket.value!.id, 501);
      expect(ctrl.currentTicket.value!.id, 501);
    });

    test('a solved question comes back with «Проблема решена?»', () async {
      final ctrl = make();
      chat = {'ticket': _ticket(501, 5), 'draft': false, 'more': false, 'messages': [_msg(3, 'technician', 'Готово')]};
      await ctrl.loadChat();
      expect(ctrl.messages.last.kind, ChatKind.solve);
      expect(ctrl.currentTicket.value, isNull);
    });

    test('later loads keep the chat on screen, only the question state changes', () async {
      final ctrl = make();
      await ctrl.loadChat();
      ctrl.handleEvent({'type': 'message', 'id': 9, 'content': 'Получилось?', 'sender': 'technician'});
      chat = {'ticket': _ticket(501, 2), 'draft': false, 'more': false, 'messages': []};
      await ctrl.loadChat();
      expect(ctrl.messages.single.content, 'Получилось?');
      expect(ctrl.chatTicket.value!.id, 501);
    });

    test('an older bridge without /chat: the current ticket as before', () async {
      final ctrl = make();
      chat = null;
      expect(await ctrl.loadChat(), isFalse);
      await ctrl.refreshCurrentTicket();
      expect(ctrl.currentTicket.value!.id, 77);
    });

    test('an assistant question shows quick replies; a reply is an ordinary message', () async {
      final ctrl = make();
      ctrl.handleEvent({'type': 'message', 'id': 5, 'sender': 'assistant', 'content': 'Что видно на принтере?',
          'options': ['Горит лампочка', 'Ничего'], 'ticket_id': null});
      final q = ctrl.messages.single;
      expect(q.assistant, isTrue);
      expect(q.options, ['Горит лампочка', 'Ничего']);
      expect(ctrl.chatDraft.value, isTrue);
      await ctrl.sendMessage('Горит лампочка');
      final reply = sent.lastWhere((r) => r.url.path == '/api/device/p1/message');
      expect(jsonDecode(reply.body), {'content': 'Горит лампочка'});
    });

    test('a technician reply about an older question says which one', () async {
      final ctrl = make();
      chat = {'ticket': _ticket(501, 2), 'draft': false, 'more': false, 'messages': []};
      await ctrl.loadChat();
      ctrl.tickets.assignAll([AgentTicket.fromJson(_ticket(400, 2, title: 'Почта'))]);
      ctrl.handleEvent({'type': 'message', 'id': 8, 'sender': 'technician', 'content': 'Починили', 'ticket_id': 400});
      ctrl.handleEvent({'type': 'message', 'id': 9, 'sender': 'technician', 'content': 'Смотрю', 'ticket_id': 501});
      expect(ctrl.messages.map((m) => m.context), ['По вопросу «Почта»', '']);
    });

    test('writing after a closed question starts a new one', () async {
      final ctrl = make();
      chat = {'ticket': _ticket(501, 5), 'draft': false, 'more': false, 'messages': []};
      await ctrl.loadChat();
      await ctrl.answerSolution(ctrl.chatTicket.value!, accepted: true);
      expect(ctrl.chatTicket.value!.status, 6);
      await ctrl.sendMessage('Теперь не работает сканер');
      expect(ctrl.chatTicket.value, isNull);
      expect(ctrl.chatDraft.value, isTrue);
      expect(ctrl.messages.any((m) => m.content == 'Новый вопрос'), isTrue);
    });

    test('«Другой вопрос» clears the chat; the previous one stays in «История»', () async {
      final ctrl = make();
      chat = {'ticket': _ticket(501, 2), 'draft': false, 'more': false,
          'messages': [_msg(1, 'client', 'Не печатает', ticket: 501)]};
      await ctrl.loadChat();
      expect(await ctrl.startNewTicket(), isTrue);
      expect(ctrl.chatTicket.value, isNull);
      expect(ctrl.messages.single.kind, ChatKind.note);
    });

    test('«Продолжить в чате» makes an open question from «История» the chat', () async {
      final ctrl = make();
      ctrl.showHistory.value = true;
      expect(await ctrl.continueTicket(AgentTicket.fromJson(_ticket(400, 2, title: 'Почта'))), isNull);
      expect(sent.last.url.path, '/api/device/p1/tickets/400/continue');
      expect(ctrl.chatTicket.value!.id, 400);
      expect(ctrl.messages.single.content, 'Не уходит почта');
      expect(ctrl.showHistory.value, isFalse);
    });

    test('«Продолжить в чате» while a new question is on its way: told to wait', () async {
      final ctrl = make();
      final client = BridgeClient(baseUrl: 'http://test', httpClient: MockClient((req) async =>
          _json({'detail': 'draft_pending'}, 409)));
      final c = AgentController(bridgeClient: client, sseClient: SseClient(baseUrl: 'http://test',
          httpClient: MockClient((_) async => http.Response('', 200))), getPeerId: () async => 'p1');
      expect(await c.continueTicket(AgentTicket.fromJson(_ticket(400, 2))), contains('несколько секунд'));
      expect(ctrl.chatTicket.value, isNull);
    });
  });
}
