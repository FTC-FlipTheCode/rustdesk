import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_hbb/yapomogu/agent_secret.dart';
import 'package:flutter_hbb/yapomogu/bridge_client.dart';
import 'package:flutter_hbb/yapomogu/sse_client.dart';

// Task 17: every request keyed by the peer id carries X-Agent-Secret once the agent has one.

http.Response _json(Object body, [int status = 200]) =>
    http.Response(jsonEncode(body), status, headers: {'content-type': 'application/json'});

void main() {
  setUp(AgentSecret.clearCache);

  test('chat, tickets, sysinfo and screenshot requests carry the stored secret', () async {
    SharedPreferences.setMockInitialValues({'yp_agent_secret': 's3cret'});
    final seen = <String, String?>{};
    final client = BridgeClient(baseUrl: 'http://test', httpClient: MockClient((req) async {
      seen[req.url.path] = req.headers['X-Agent-Secret'];
      if (req.url.path.endsWith('/messages') || req.url.path.endsWith('/tickets')) return _json([]);
      if (req.url.path.endsWith('/sysinfo')) return http.Response('', 204);
      return _json({'ok': true});
    }));

    await client.getMessages('p1');
    await client.sendMessage('p1', 'привет');
    await client.ackMessage('p1', 7);
    await client.getTickets('p1');
    await client.reportSysinfo('p1', {'hostname': 'pc'});
    await client.sendScreenshot('p1', utf8.encode('png'));

    expect(seen.values.toSet(), {'s3cret'});
    expect(seen.length, 6);
  });

  test('before enrolment nothing is added (old bridges and pending devices keep working)', () async {
    SharedPreferences.setMockInitialValues({});
    String? header = 'unset';
    final client = BridgeClient(baseUrl: 'http://test', httpClient: MockClient((req) async {
      header = req.headers['X-Agent-Secret'];
      return _json([]);
    }));

    await client.getMessages('p1');

    expect(header, isNull);
  });

  test('the screenshot keeps its PNG content type next to the secret', () async {
    String? type;
    final client = BridgeClient(
        baseUrl: 'http://test',
        secretHeaders: () async => {'X-Agent-Secret': 's'},
        httpClient: MockClient((req) async {
          type = req.headers['Content-Type'];
          return _json({'ok': true});
        }));

    await client.sendScreenshot('p1', utf8.encode('png'));

    expect(type, 'image/png');
  });

  test('the event stream carries the secret too', () async {
    String? header;
    final sse = SseClient(
        baseUrl: 'http://test',
        secretHeaders: () async => {'X-Agent-Secret': 's3cret'},
        httpClient: MockClient.streaming((req, _) async {
          header = req.headers['X-Agent-Secret'];
          return http.StreamedResponse(Stream.value(utf8.encode('data: {"type":"x"}\n\n')), 200);
        }));

    final events = await sse.subscribe('p1').toList();

    expect(header, 's3cret');
    expect(events.single['type'], 'x');
  });

  test('a secret saved by the main window is seen by a client created earlier', () async {
    SharedPreferences.setMockInitialValues({});
    expect(await AgentSecret.get(), isNull);

    await AgentSecret.save('fresh');

    expect(await AgentSecret.get(), 'fresh');
    await AgentSecret.forget();
    AgentSecret.clearCache();
    expect(await AgentSecret.get(), isNull);
  });
}
