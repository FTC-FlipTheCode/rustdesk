import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'access_policy.dart';

// [agent] The native half of AccessSync: writes a plan into RustDesk's own settings.
// Kept apart so the sync logic can be unit-tested without the native bridge.
Future<void> applyAccessPlan(AccessPlan plan) async {
  await bind.mainSetPermanentPasswordWithResult(password: plan.permanentPassword ?? '');
  await bind.mainSetOption(key: kOptionVerificationMethod, value: plan.verificationMethod);
  await bind.mainSetOption(key: kOptionApproveMode, value: plan.approveMode);
}

/// RustDesk option the service reads its enrolment token from (src/yapomogu_jobs.rs).
const kYpServiceEnrollTokenOption = 'yp-service-enroll-token';

// [agent] Remote jobs (ADR 0016): the token goes to the installed service through RustDesk's own options.
Future<void> handOverServiceToken(String token) =>
    bind.mainSetOption(key: kYpServiceEnrollTokenOption, value: token);
