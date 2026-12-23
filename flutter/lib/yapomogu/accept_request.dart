import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:window_manager/window_manager.dart';
import 'theme.dart';
import 'package:provider/provider.dart';

import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/models/server_model.dart';
import 'agent_bindings.dart';
import 'bridge_client.dart';
import 'cm_window.dart';
import 'requester.dart';

export 'requester.dart' show kYpAcceptSeconds;

// [agent] «Специалист просит подключиться»: our own request window instead of the stock connection
// manager. It answers the stock login request (Принять / Отклонить) and declines by itself after
// kYpAcceptSeconds. Connections that never asked (a password connection) are remembered by the banner.
// Task 41: only an ID from «Сотрудники» is shown as our specialist (requester.dart); the window stays on
// top and rings so a client away from the screen notices it.

const kYpAcceptSize = Size(440, 360);

/// Connection ids this window asked about; the banner treats every other session as «по паролю».
final Set<int> ypAskedConnections = {};

/// The remote-control request waiting for an answer, or null (file transfer and the rest keep the stock window).
Client? pendingClient(List<Client> clients) {
  for (final c in clients) {
    if (!c.authorized && !c.disconnected && c.type_() == ClientType.remote) return c;
  }
  return null;
}

String ypInitials(String name) {
  final parts = name.trim().split(RegExp(r'\s+')).where((p) => p.isNotEmpty).toList();
  if (parts.isEmpty) return 'IT';
  return parts.take(2).map((p) => p.substring(0, 1).toUpperCase()).join();
}

class YpAcceptRequest extends StatefulWidget {
  final Client client;
  const YpAcceptRequest({super.key, required this.client});
  @override
  State<YpAcceptRequest> createState() => _YpAcceptRequestState();
}

/// Open request windows: the shared window leaves «always on top» only when the last one closes.
int _onTop = 0;

class _YpAcceptRequestState extends State<YpAcceptRequest> {
  final _bridge = BridgeClient(baseUrl: AgentBindings.bridgeUrl);
  Timer? _tick;
  int _left = kYpAcceptSeconds;
  Requester _who = Requester.checking;
  bool _answered = false;

  @override
  void initState() {
    super.initState();
    ypAskedConnections.add(widget.client.id);
    ypHoldWindow(kYpAcceptSize, Alignment.center, focus: true);
    if (_onTop++ == 0) windowManager.setAlwaysOnTop(true).catchError((_) {});
    _ring();
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      ypHoldWindow(kYpAcceptSize, Alignment.center);
      setState(() => _left--);
      if (_left <= 0) _answer(false);
      if (!_answered && _left > 0 && (kYpAcceptSeconds - _left) % kYpAcceptRingEvery == 0) _ring();
    });
    _lookup();
  }

  void _ring() => SystemSound.play(SystemSoundType.alert).catchError((_) {});

  Future<void> _lookup() async {
    Requester who;
    try {
      who = await _bridge.lookupStaff(await bind.mainGetMyId(), widget.client.peerId);
    } catch (_) {
      who = Requester.unverified;
    }
    if (mounted) setState(() => _who = who);
  }

  @override
  void dispose() {
    _tick?.cancel();
    if (--_onTop == 0) windowManager.setAlwaysOnTop(false).catchError((_) {});
    super.dispose();
  }

  void _answer(bool accept) {
    if (_answered || !mounted) return;
    _answered = true;
    Provider.of<ServerModel>(context, listen: false).sendLoginResponse(widget.client, accept);
  }

  @override
  Widget build(BuildContext context) {
    final t = requestText(_who, widget.client.peerId);
    final staff = _who.kind == RequesterKind.staff;
    const warnColor = Color(0xFFB91C1C);
    return Material(
      color: Colors.white,
      child: Column(children: [
        Container(
          height: 52,
          padding: const EdgeInsets.symmetric(horizontal: 20),
          alignment: Alignment.centerLeft,
          decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: Color(0xFFDEE8CB)))),
          child: const YpLogo(width: 108),
        ),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(24, 18, 24, 14),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                CircleAvatar(
                  radius: 22,
                  backgroundColor: staff ? const Color(0xFFE9F7C8) : const Color(0xFFFDECEC),
                  child: staff
                      ? Text(ypInitials(_who.name),
                          style: const TextStyle(color: Color(0xFF0E5F2A), fontWeight: FontWeight.w700, fontSize: 16))
                      : Icon(t.warn ? Icons.warning_amber_rounded : Icons.help_outline,
                          color: t.warn ? warnColor : const Color(0xFF5C685A)),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(t.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: Color(0xFF1B2B1F))),
                    const SizedBox(height: 2),
                    Text(t.subtitle,
                        style: TextStyle(
                            fontSize: 13,
                            color: t.warn ? warnColor : const Color(0xFF44503F),
                            fontWeight: t.warn ? FontWeight.w600 : FontWeight.normal)),
                  ]),
                ),
              ]),
              const SizedBox(height: 14),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                decoration: BoxDecoration(color: const Color(0xFFF3FBE3), borderRadius: BorderRadius.circular(8)),
                child: const Text(
                    'После «Принять» он увидит экран и сможет управлять мышью и клавиатурой.\nЗакончить сеанс можно в любой момент.',
                    style: TextStyle(fontSize: 13, color: Color(0xFF44503F), height: 1.4)),
              ),
              const Spacer(),
              Row(children: [
                Expanded(
                  child: ElevatedButton(
                    onPressed: _answered ? null : () => _answer(true),
                    // Not (yet) known as our staff: «Принять» is not the obvious choice.
                    style: ElevatedButton.styleFrom(
                      backgroundColor: staff ? YpColors.lime : Colors.white,
                      foregroundColor: staff ? YpColors.onLime : const Color(0xFF1B2B1F),
                      elevation: staff ? null : 0,
                      side: staff ? null : const BorderSide(color: Color(0xFFCCD8B8)),
                      minimumSize: const Size.fromHeight(46),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                    ),
                    child: const Text('Принять', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: OutlinedButton(
                    onPressed: _answered ? null : () => _answer(false),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: const Color(0xFF1B2B1F),
                      minimumSize: const Size.fromHeight(46),
                      side: const BorderSide(color: Color(0xFFCCD8B8)),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                    ),
                    child: const Text('Отклонить', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
                  ),
                ),
              ]),
              const SizedBox(height: 8),
              Center(
                child: Text('Если не ответить, запрос отклонится через ${_left < 0 ? 0 : _left} с',
                    style: const TextStyle(fontSize: 12, color: Color(0xFF5C685A))),
              ),
            ]),
          ),
        ),
      ]),
    );
  }
}
