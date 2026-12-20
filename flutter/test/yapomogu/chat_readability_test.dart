import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:flutter_hbb/yapomogu/agent_controller.dart';
import 'package:flutter_hbb/yapomogu/bridge_client.dart';
import 'package:flutter_hbb/yapomogu/sse_client.dart';
import 'package:flutter_hbb/yapomogu/theme.dart';
import 'package:flutter_hbb/yapomogu/pages/chat_page.dart';

// The owner could hardly read the status notes in the chat (pale text on pale green).

void main() {
  test('contrastRatio follows WCAG', () {
    expect(contrastRatio(Colors.black, Colors.white), closeTo(21, 0.01));
    expect(contrastRatio(Colors.white, Colors.white), closeTo(1, 0.01));
  });

  test('status notes: dark text on the chip, well above WCAG AA', () {
    for (final tone in NoteTone.values) {
      final (bg, _, fg) = notePalette(tone);
      expect(contrastRatio(fg, bg), greaterThanOrEqualTo(7), reason: '$tone');
    }
  });

  test('«Пишете в заявку #N» strip and the time under a technician message', () {
    expect(contrastRatio(YpColors.onLime, kCurrentTicketStripBg), greaterThanOrEqualTo(7));
    expect(contrastRatio(YpColors.green, kCurrentTicketStripBg), greaterThanOrEqualTo(4.5));
    expect(contrastRatio(YpColors.muted, const Color(0xFFF3FBE3)), greaterThanOrEqualTo(4.5));
  });

  test('the note shows the technician name exactly as the bridge sends it', () {
    final c = MockClient((_) async => http.Response('', 204));
    final ctrl = AgentController(
      bridgeClient: BridgeClient(baseUrl: 'http://test', httpClient: c, secretHeaders: () async => {}),
      sseClient: SseClient(baseUrl: 'http://test', httpClient: c),
      getPeerId: () async => 'p1',
    );
    ctrl.onTicketEvent(const AgentTicket(id: 17452, title: 'Принтер', status: 2, statusLabel: 'В работе',
        technician: 'Алексей Петров'));
    ctrl.onTicketEvent(const AgentTicket(id: 17453, title: 'Почта', status: 2, statusLabel: 'В работе'));
    expect(ctrl.messages.map((m) => m.content),
        ['Заявка #17452 взята в работу · Алексей Петров', 'Заявка #17453 взята в работу']);
  });
}
