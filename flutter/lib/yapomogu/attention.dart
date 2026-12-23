// [agent] Task 41: a technician reply or «Проблема решена?» while the agent window is minimised or in the
// tray — a Windows notification; a click on it opens the chat (the `<scheme>://yp-chat` link comes back to
// this window through RustDesk's own URL-scheme handling, see urlLinkToCmdArgs in common.dart).
// The XML and the throttle are pure and unit-tested; showing the toast needs Windows.

import 'dart:convert';

import 'agent_controller.dart';

/// Host of the link a notification opens: `yapomogu://yp-chat`.
const kYpChatUriHost = 'yp-chat';

/// Text of the notification for [a]; a long message is cut, the whole of it is in the chat.
(String, String) notificationText(ChatAttention a) {
  switch (a.kind) {
    case AttentionKind.message:
      final t = a.text.trim().replaceAll(RegExp(r'\s+'), ' ');
      return ('Я ПОМОГУ! · ответ техника', t.length > 160 ? '${t.substring(0, 157)}…' : t);
    case AttentionKind.solved:
      return ('Я ПОМОГУ! · проблема решена?', a.text);
  }
}

String _xmlEscape(String s) => s
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;')
    .replaceAll("'", '&apos;');

/// Toast XML: a click launches [launch] (protocol activation), the default sound plays.
String toastXml({required String title, required String body, required String launch}) =>
    '<toast activationType="protocol" launch="${_xmlEscape(launch)}">'
    '<visual><binding template="ToastGeneric">'
    '<text>${_xmlEscape(title)}</text><text>${_xmlEscape(body)}</text>'
    '</binding></visual><audio src="ms-winsoundevent:Notification.IM"/></toast>';

/// AUMID stock RustDesk uses for its own toasts (src/core_main.rs, Toast::POWERSHELL_APP_ID).
const _powershellAumid = r'{1AC14E77-02E7-4E5D-B744-2EB1AE5198B7}\WindowsPowerShell\v1.0\powershell.exe';

/// PowerShell that shows [xml]; the XML goes in as base64, so no text of a message can break the script.
String toastScript(String xml) {
  final b64 = base64.encode(utf8.encode(xml));
  return r'$ErrorActionPreference="Stop";'
      r'[Windows.UI.Notifications.ToastNotificationManager,Windows.UI.Notifications,ContentType=WindowsRuntime]|Out-Null;'
      r'[Windows.Data.Xml.Dom.XmlDocument,Windows.Data.Xml.Dom.XmlDocument,ContentType=WindowsRuntime]|Out-Null;'
      '\$x=New-Object Windows.Data.Xml.Dom.XmlDocument;'
      '\$x.LoadXml([Text.Encoding]::UTF8.GetString([Convert]::FromBase64String("$b64")));'
      '[Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier("$_powershellAumid")'
      '.Show([Windows.UI.Notifications.ToastNotification]::new(\$x))';
}

/// Decides when to notify: «Проблема решена?» always, technician messages at most once per [minGap]
/// (missed messages fetched on reconnect come in a burst), and never while the window is in front.
class ChatNotifier {
  final Future<bool> Function() windowInFront;
  final Future<void> Function(String title, String body) show;
  final Duration minGap;
  final DateTime Function() clock;
  DateTime? _lastMessage;

  ChatNotifier({required this.windowInFront, required this.show, this.minGap = const Duration(seconds: 20),
      DateTime Function()? clock})
      : clock = clock ?? DateTime.now;

  Future<void> call(ChatAttention a) async {
    try {
      if (await windowInFront()) return;
      if (a.kind == AttentionKind.message) {
        final now = clock();
        final last = _lastMessage;
        if (last != null && now.difference(last) < minGap) return;
        _lastMessage = now;
      }
      final (title, body) = notificationText(a);
      await show(title, body);
    } catch (_) {
      // a notification is a courtesy: the badge in the sidebar is still there
    }
  }
}
