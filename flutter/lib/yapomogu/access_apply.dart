import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:get/get.dart';
import 'access_policy.dart';

/// RustDesk approve-mode as this window last set or read it: the home screen hint follows it (task 41).
/// Read at start (enforceClickApproval) and set by every applied plan.
final RxString ypApproveMode = RxString('click');

// [agent] The native half of AccessSync: writes a plan into RustDesk's own settings.
// Kept apart so the sync logic can be unit-tested without the native bridge.
Future<void> applyAccessPlan(AccessPlan plan) async {
  await bind.mainSetPermanentPasswordWithResult(password: plan.permanentPassword ?? '');
  await bind.mainSetOption(key: kOptionVerificationMethod, value: plan.verificationMethod);
  await bind.mainSetOption(key: kOptionApproveMode, value: plan.approveMode);
  ypApproveMode.value = plan.approveMode;
}

// [agent] At start (task 41): the stock mode ('' — click or the one-time password) becomes click.
Future<void> enforceClickApproval() async {
  final now = await bind.mainGetOption(key: kOptionApproveMode);
  final fix = approveModeFix(now);
  if (fix != null) await bind.mainSetOption(key: kOptionApproveMode, value: fix);
  ypApproveMode.value = fix ?? now;
}

/// RustDesk option the service reads its enrolment token from (src/yapomogu_jobs.rs).
const kYpServiceEnrollTokenOption = 'yp-service-enroll-token';

// [agent] Remote jobs (ADR 0016): the token goes to the installed service through RustDesk's own options.
Future<void> handOverServiceToken(String token) =>
    bind.mainSetOption(key: kYpServiceEnrollTokenOption, value: token);
