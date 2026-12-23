import 'dart:async';

import 'package:flutter/material.dart';
import 'theme.dart';
import 'package:window_manager/window_manager.dart';

import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/models/server_model.dart';
import 'accept_request.dart';
import 'agent_bindings.dart';
import 'bridge_client.dart';
import 'cm_window.dart';
import 'requester.dart';

// [agent] "Техник подключён" banner. It replaces the stock connection-manager window
// (the --cm process, which alone knows the session) while a technician is connected
// and authorised; approvals, chat and file transfer keep the stock window.

const kYpBannerSize = Size(560, 44);
final Map<int, DateTime> _startedAt = {}; // connection id → first seen, for the timer

/// The connection to show as a banner, or null to keep the stock window.
Client? bannerClient(List<Client> clients) {
  if (clients.isEmpty || clients.any((c) => !c.authorized)) return null;
  for (final c in clients) {
    if (!c.disconnected && c.type_() == ClientType.remote) return c;
  }
  return null;
}

class YpSessionBanner extends StatefulWidget {
  final Client client;
  const YpSessionBanner({super.key, required this.client});
  @override
  State<YpSessionBanner> createState() => _YpSessionBannerState();
}

class _YpSessionBannerState extends State<YpSessionBanner> {
  final _bridge = BridgeClient(baseUrl: AgentBindings.bridgeUrl);
  late final DateTime _since;
  Timer? _tick;
  Requester _who = Requester.checking;
  bool _ending = false;

  @override
  void initState() {
    super.initState();
    _since = _startedAt.putIfAbsent(widget.client.id, DateTime.now);
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      ypHoldWindow(kYpBannerSize, Alignment.topCenter); // the stock code may hide or resize it after us
      setState(() {});
    });
    ypHoldWindow(kYpBannerSize, Alignment.topCenter, focus: true);
    _lookupName();
  }

  Future<void> _lookupName() async {
    final who = await _bridge.lookupStaff(await bind.mainGetMyId(), widget.client.peerId);
    if (mounted) setState(() => _who = who);
  }

  @override
  void dispose() {
    _tick?.cancel();
    windowManager.setSizeAlignment(kConnectionManagerWindowSizeClosedChat, Alignment.topRight);
    super.dispose();
  }

  Future<void> _end() async {
    setState(() => _ending = true);
    bind.cmCloseConnection(connId: widget.client.id);
    try {
      await _bridge.sessionEnded(await bind.mainGetMyId());
    } catch (_) {}
  }

  String get _elapsed {
    final d = DateTime.now().difference(_since);
    String two(int n) => n.toString().padLeft(2, '0');
    return '${two(d.inHours)}:${two(d.inMinutes % 60)}:${two(d.inSeconds % 60)}';
  }

  /// The technician came in with the unattended-access password: that mode is on and nobody was asked.
  /// (RustDesk may also let a recent peer back in without asking; that stays a normal green session.)
  bool get _byPassword =>
      !ypAskedConnections.contains(widget.client.id) && bind.mainGetOptionSync(key: kOptionApproveMode) == 'password';

  @override
  Widget build(BuildContext context) {
    // Task 41: only an ID from «Сотрудники» is named «техник»; the name RustDesk sends is not trusted.
    final (lead, bold, tail) = sessionLine(_who, widget.client.peerId, byPassword: _byPassword);
    return Material(
      // Green: the client accepted. Navy with a lock: unattended access, nobody was asked.
      color: _byPassword ? _kPasswordSession : YpColors.green,
      child: DragToMoveArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Row(children: [
            _byPassword
                ? const Icon(Icons.lock_outline, size: 16, color: Colors.white)
                : Container(width: 10, height: 10, decoration: const BoxDecoration(color: YpColors.lime, shape: BoxShape.circle)),
            const SizedBox(width: 12),
            Expanded(
              child: Text.rich(
                TextSpan(children: [
                  TextSpan(text: lead),
                  TextSpan(text: bold, style: const TextStyle(fontWeight: FontWeight.w700)),
                  TextSpan(text: tail),
                ]),
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: Colors.white, fontSize: 13),
              ),
            ),
            Text(_elapsed, style: const TextStyle(color: Color(0xDDFFFFFF), fontSize: 13, fontFeatures: [FontFeature.tabularFigures()])),
            const SizedBox(width: 12),
            ElevatedButton(
              onPressed: _ending ? null : _end,
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.white,
                foregroundColor: _byPassword ? _kPasswordSession : YpColors.green,
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(9)),
              ),
              child: Text(_ending ? 'Завершаем…' : 'Завершить сеанс', style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700)),
            ),
          ]),
        ),
      ),
    );
  }
}

const _kPasswordSession = Color(0xFF1E3A5F);
