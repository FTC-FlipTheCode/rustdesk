// Task 41: a Windows notification for a technician reply while the window is not in front.
import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_hbb/yapomogu/agent_controller.dart';
import 'package:flutter_hbb/yapomogu/attention.dart';

void main() {
  group('toast', () {
    test('the XML escapes the text and opens the chat link on a click', () {
      final x = toastXml(title: 'T', body: '<script> & "q"', launch: 'yapomogu://yp-chat');
      expect(x, contains('launch="yapomogu://yp-chat"'));
      expect(x, contains('activationType="protocol"'));
      expect(x, contains('&lt;script&gt; &amp; &quot;q&quot;'));
      expect(x, isNot(contains('<script>')));
    });

    test('the script carries the XML as base64: no message text reaches PowerShell as code', () {
      final xml = toastXml(title: 'T', body: r'"; Remove-Item C:\ -Recurse; $(calc)', launch: 'x://y');
      final script = toastScript(xml);
      expect(script, isNot(contains('Remove-Item')));
      expect(script, contains(base64.encode(utf8.encode(xml))));
    });

    test('a long message is cut, the whole text is in the chat', () {
      final (title, body) = notificationText(ChatAttention(AttentionKind.message, 'а' * 400));
      expect(title, contains('ответ техника'));
      expect(body.length, 158);
      expect(body.endsWith('…'), isTrue);
    });
  });

  group('ChatNotifier', () {
    late DateTime now;
    late List<String> shown;
    late bool inFront;
    ChatNotifier notifier() => ChatNotifier(
          windowInFront: () async => inFront,
          show: (t, b) async => shown.add(b),
          clock: () => now,
        );

    setUp(() {
      now = DateTime(2026, 12, 23, 10);
      shown = [];
      inFront = false;
    });

    test('a burst of messages (missed ones on reconnect) is one notification', () async {
      final n = notifier();
      await n(const ChatAttention(AttentionKind.message, 'раз'));
      await n(const ChatAttention(AttentionKind.message, 'два'));
      expect(shown, ['раз']);
      now = now.add(const Duration(seconds: 21));
      await n(const ChatAttention(AttentionKind.message, 'три'));
      expect(shown, ['раз', 'три']);
    });

    test('«Проблема решена?» is always shown', () async {
      final n = notifier();
      await n(const ChatAttention(AttentionKind.message, 'раз'));
      await n(const ChatAttention(AttentionKind.solved, 'Заявка #5'));
      expect(shown, ['раз', 'Заявка #5']);
    });

    test('the window is in front: no notification', () async {
      inFront = true;
      await notifier()(const ChatAttention(AttentionKind.message, 'раз'));
      expect(shown, isEmpty);
    });

    test('a failing toast does not break the chat', () async {
      final n = ChatNotifier(windowInFront: () async => false, show: (_, __) async => throw Exception('no WinRT'));
      await n(const ChatAttention(AttentionKind.message, 'раз'));
    });
  });
}
