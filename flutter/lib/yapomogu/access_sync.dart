import 'dart:async';

import 'access_policy.dart';
import 'agent_secret.dart';
import 'bridge_client.dart';

// [agent] Unattended access: once an hour ask the bridge whether technicians may connect without the
// client pressing «Принять». The bridge derives and rotates the password; this agent only applies it to
// RustDesk. The one-time agent secret that proves this computer to the bridge lives in SharedPreferences
// (agent_secret.dart); the password itself is never written by us.

class AccessSync {
  final BridgeClient bridge;
  final Future<String> Function() getPeerId;

  /// Sets the RustDesk options a plan describes (the native side, see access_apply.dart).
  final Future<void> Function(AccessPlan) apply;

  /// Passes a one-time enrolment token to the RustDesk service (remote jobs, ADR 0016). Only this window
  /// holds the agent secret, so only it can get one: a RustDesk ID alone must not enrol a service.
  final Future<void> Function(String token)? handOverServiceToken;

  /// Run once at start, before the bridge answers: no one-time password lets a technician in without
  /// «Принять» (task 41); unattended access ('password' mode) is left as it is.
  final Future<void> Function()? enforceClick;
  AccessSync({required this.bridge, required this.getPeerId, required this.apply, this.handOverServiceToken,
      this.enforceClick});

  static const _firstCheck = Duration(minutes: 1);
  static const _interval = Duration(hours: 1);
  Timer? _timer;
  bool _busy = false;

  void start() {
    enforceClick?.call().catchError((_) {});
    Timer(_firstCheck, sync);
    _timer = Timer.periodic(_interval, (_) => sync());
  }

  void stop() => _timer?.cancel();

  Future<void> sync() async {
    if (_busy) return;
    _busy = true;
    try {
      final peerId = await getPeerId();
      var secret = await _secret(peerId);
      if (secret == null) return; // not confirmed yet, or enrolled before: try again later
      await _serviceToken(peerId, secret);
      AccessState? state;
      try {
        state = await bridge.fetchAccess(peerId, secret);
      } on AgentSecretRejected {
        // An admin let this agent enrol again (it was reinstalled, or its key leaked): take a new key now.
        await AgentSecret.forget();
        secret = await _secret(peerId);
        if (secret == null) return;
        // The service lost its key too (registration reset): hand it a token with the new key at once.
        await _serviceToken(peerId, secret);
        state = await bridge.fetchAccess(peerId, secret);
      }
      if (state == null) return;
      await apply(planFor(unattended: state.unattended, password: state.password));
    } catch (_) {
      // offline or bridge down: the next round retries, the current settings stay as they are
    } finally {
      _busy = false;
    }
  }

  Future<String?> _secret(String peerId) async {
    final stored = await AgentSecret.get();
    if (stored != null) return stored;
    final secret = await bridge.enroll(peerId);
    if (secret != null) await AgentSecret.save(secret);
    return secret;
  }

  Future<void> _serviceToken(String peerId, String secret) async {
    final handOver = handOverServiceToken;
    if (handOver == null) return;
    try {
      final token = await bridge.serviceToken(peerId, secret);
      if (token != null) await handOver(token);
    } catch (_) {
      // the next round asks again; unattended access below does not depend on it
    }
  }
}
