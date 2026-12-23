// [agent] What to configure in RustDesk for the unattended-access state the bridge reports.
// Pure, so it is unit-tested without the native bridge.

class AccessPlan {
  /// The permanent password to set, or null to clear it.
  final String? permanentPassword;

  /// RustDesk `approve-mode`: 'password' = no click needed, 'click' = only «Принять» lets a technician in,
  /// '' = RustDesk default (click or the one-time password) — never used by the agent (task 41).
  final String approveMode;

  /// RustDesk `verification-method`: 'use-permanent-password' or '' (temporary or permanent).
  final String verificationMethod;

  const AccessPlan({this.permanentPassword, required this.approveMode, required this.verificationMethod});

  @override
  bool operator ==(Object other) =>
      other is AccessPlan &&
      other.permanentPassword == permanentPassword &&
      other.approveMode == approveMode &&
      other.verificationMethod == verificationMethod;

  @override
  int get hashCode => Object.hash(permanentPassword, approveMode, verificationMethod);
}

/// Switched on and a password delivered: technicians connect with it and the client is not asked.
/// Anything else: the client sees the request and presses «Принять»; no password opens the PC (task 41:
/// the stock '' mode let the one-time password in without a click).
AccessPlan planFor({required bool unattended, String? password}) {
  if (unattended && password != null && password.isNotEmpty) {
    return AccessPlan(
        permanentPassword: password, approveMode: 'password', verificationMethod: 'use-permanent-password');
  }
  return const AccessPlan(approveMode: 'click', verificationMethod: '');
}

/// At start, before the bridge answers: the stock mode becomes 'click'; 'password' (unattended access the
/// bridge switched on) and 'click' stay. Null — nothing to change.
String? approveModeFix(String current) => current.isEmpty ? 'click' : null;

/// The hint next to the ID on the home screen (task 41): it must match the RustDesk approve-mode.
String connectHint(String approveMode) => approveMode == 'password'
    ? 'Продиктуйте ID технику. Техники «Я ПОМОГУ!» подключаются к этому компьютеру без подтверждения — '
        'во время сеанса сверху будет плашка.'
    : 'Продиктуйте ID технику: он подключится, только когда вы нажмёте «Принять».';
