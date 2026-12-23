// Task 41: an unknown ID asking to connect must not look like our specialist.
import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:flutter_hbb/yapomogu/bridge_client.dart';
import 'package:flutter_hbb/yapomogu/requester.dart';
import 'package:flutter_hbb/yapomogu/access_policy.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('BridgeClient.lookupStaff', () {
    BridgeClient client(int status, Object body) => BridgeClient(
        baseUrl: 'http://test',
        secretHeaders: () async => {},
        httpClient: MockClient((req) async {
          expect(req.url.path, '/api/device/me/technician/123456789');
          return http.Response.bytes(utf8.encode(jsonEncode(body)), status, headers: {'content-type': 'application/json'});
        }));

    test('a staff ID gives its name', () async {
      final r = await client(200, {'name': 'Иванов Иван'}).lookupStaff('me', '123456789');
      expect(r.kind, RequesterKind.staff);
      expect(r.name, 'Иванов Иван');
    });

    test('404 unknown_technician: a stranger', () async {
      final r = await client(404, {'detail': 'unknown_technician'}).lookupStaff('me', '123456789');
      expect(r.kind, RequesterKind.unknown);
    });

    test('any other answer: not verified (neither ours nor a stranger for sure)', () async {
      expect((await client(500, {'detail': 'x'}).lookupStaff('me', '123456789')).kind, RequesterKind.unverified);
      expect((await client(401, {'detail': 'agent_secret_required'}).lookupStaff('me', '123456789')).kind,
          RequesterKind.unverified);
    });

    test('a bridge that does not answer within the timeout: not verified', () async {
      final c = BridgeClient(baseUrl: 'http://test', secretHeaders: () async => {},
          httpClient: MockClient((_) => Future.delayed(const Duration(seconds: 2), () => http.Response('{}', 200))));
      final r = await c.lookupStaff('me', '1', timeout: const Duration(milliseconds: 50));
      expect(r.kind, RequesterKind.unverified);
    });

    test('offline: not verified', () async {
      final c = BridgeClient(baseUrl: 'http://test', secretHeaders: () async => {},
          httpClient: MockClient((_) async => throw http.ClientException('offline')));
      expect((await c.lookupStaff('me', '1')).kind, RequesterKind.unverified);
    });
  });

  group('the request window', () {
    test('staff: name and our brand', () {
      final t = requestText(const Requester(RequesterKind.staff, 'Иванов Иван'), '123456789');
      expect(t.title, 'Иванов Иван просит подключиться');
      expect(t.subtitle, contains('«Я ПОМОГУ!»'));
      expect(t.warn, isFalse);
    });

    test('unknown: the ID, a warning, no brand as a guarantee', () {
      final t = requestText(Requester.unknown, '123456789');
      expect(t.title, 'Неизвестный ID 123 456 789 просит подключиться');
      expect(t.subtitle, contains('Не принимайте, если вы не просили помощь'));
      expect(t.subtitle, isNot(contains('Специалист техподдержки')));
      expect(t.warn, isTrue);
    });

    test('not verified or still checking: never "Специалист техподдержки"', () {
      for (final r in [Requester.unverified, Requester.checking]) {
        final t = requestText(r, '123456789');
        expect(t.title, 'ID 123 456 789 просит подключиться');
        expect(t.subtitle, isNot(contains('Специалист техподдержки')));
      }
      expect(requestText(Requester.unverified, '1').warn, isTrue);
    });

    test('60 seconds to answer', () => expect(kYpAcceptSeconds, 60));

    test('IDs are grouped by three from the right', () {
      expect(formatRustdeskId('123456789'), '123 456 789');
      expect(formatRustdeskId('1234567890'), '1 234 567 890');
      expect(formatRustdeskId('abc'), 'abc');
    });
  });

  group('the session banner', () {
    test('staff: «Техник <имя> подключён»; a stranger is never «техник»', () {
      expect(sessionLine(const Requester(RequesterKind.staff, 'Иван'), '1234567', byPassword: false),
          ('Техник ', 'Иван', ' подключён к вашему компьютеру'));
      final (lead, bold, tail) = sessionLine(Requester.unknown, '123456789', byPassword: false);
      expect('$lead$bold$tail', 'Подключён неизвестный ID 123 456 789');
      expect('$lead$bold$tail', isNot(contains('Техник')));
    });
  });

  group('the home screen hint (task 41)', () {
    test('click mode: the technician gets in only after «Принять»', () {
      expect(connectHint('click'), contains('только когда вы нажмёте «Принять»'));
    });

    test('unattended access: no promise of a click', () {
      final h = connectHint('password');
      expect(h, isNot(contains('Принять')));
      expect(h, contains('без подтверждения'));
    });
  });
}
