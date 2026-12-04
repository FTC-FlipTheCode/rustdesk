import 'dart:async';
import 'dart:convert';
import 'package:http/http.dart' as http;

import 'agent_secret.dart';

class SseClient {
  final String baseUrl;
  final http.Client _http;

  /// The bridge sends a keepalive every 30 s; silence past this means the connection is dead.
  final Duration idleTimeout;

  /// X-Agent-Secret (task 17); empty before enrolment.
  final Future<Map<String, String>> Function() _secretHeaders;

  SseClient({required this.baseUrl, http.Client? httpClient, this.idleTimeout = const Duration(seconds: 75),
      Future<Map<String, String>> Function()? secretHeaders})
      : _http = httpClient ?? http.Client(),
        _secretHeaders = secretHeaders ?? AgentSecret.headers;

  /// Events from the bridge. [onOpen] fires once the bridge has accepted the stream.
  /// The stream errors on a non-200 answer or a silent connection, and ends when the bridge closes it.
  Stream<Map<String, dynamic>> subscribe(String peerId, {void Function()? onOpen}) async* {
    final request = http.Request('GET', Uri.parse('$baseUrl/api/device/$peerId/events'));
    request.headers['Accept'] = 'text/event-stream';
    request.headers['Cache-Control'] = 'no-cache';
    request.headers.addAll(await _secretHeaders());

    final response = await _http.send(request);
    if (response.statusCode != 200) {
      throw http.ClientException('events: HTTP ${response.statusCode}', request.url);
    }
    onOpen?.call();
    final stream = response.stream
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .timeout(idleTimeout);

    await for (final line in stream) {
      if (line.startsWith('data: ')) {
        final payload = line.substring(6).trim();
        if (payload.isNotEmpty) {
          try {
            yield jsonDecode(payload) as Map<String, dynamic>;
          } catch (_) {
            // malformed JSON — skip
          }
        }
      }
      // keepalive comments (`: keepalive`) only reset the idle timeout
    }
  }

  void dispose() => _http.close();
}
