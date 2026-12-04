import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

// [agent] Task 17: the one-time agent secret from `/enroll` proves this computer to the bridge on every
// request keyed by its RustDesk ID (chat, tickets, sysinfo, SSE). Without it anyone who knows the ID could
// read the chat with the technician. It lives in SharedPreferences: the main window enrols and saves it,
// the connection-manager window (a separate process) reads the same file, hence the reload.

class AgentSecret {
  static const prefsKey = 'yp_agent_secret';
  static const _retryAfter = Duration(seconds: 60);

  static String? _cached;
  static DateTime? _lastMiss;

  /// The secret, or null before this PC is enrolled. A miss is re-checked at most once a minute.
  static Future<String?> get() async {
    if (_cached != null) return _cached;
    final now = DateTime.now();
    if (_lastMiss != null && now.difference(_lastMiss!) < _retryAfter) return null;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      _cached = prefs.getString(prefsKey);
    } catch (_) {
      _cached = null; // no preferences store (tests, broken profile): behave like an old build
    }
    if (_cached == null) _lastMiss = now;
    return _cached;
  }

  static Future<void> save(String secret) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(prefsKey, secret);
    _cached = secret;
    _lastMiss = null;
  }

  /// The bridge no longer accepts the secret (an admin let the agent enrol again): drop it.
  static Future<void> forget() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(prefsKey);
    _cached = null;
    _lastMiss = null;
  }

  static Future<Map<String, String>> headers() async {
    final secret = await get();
    return secret == null ? const {} : {'X-Agent-Secret': secret};
  }

  @visibleForTesting
  static void clearCache() {
    _cached = null;
    _lastMiss = null;
  }
}
