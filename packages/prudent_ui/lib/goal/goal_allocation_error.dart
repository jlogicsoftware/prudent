import 'package:zen_core/zen_core.dart';

import 'package:prudent_proto/generated/prudent/v1/goal_allocations.pb.dart';
import '../failure_code.dart';
import '../l10n/generated/prudent_localizations.dart';

/// Prudent Local's rules for an envelope entry's 409s.
const _wrongStateRule = '6.23';
const _tooLittleRule = '6.24';
const _freeMoneyRule = '6.26';

/// Why an envelope entry of [kind] was not written, in the user's language (ADR-147). The server's
/// 409 carries no rule, so its sentence names every reason that kind of entry can be refused for.
///
/// [freeMoneyLeavesOut] says the free money on screen leaves out changes two devices disagree about:
/// Prudent Local then refuses an addition under the same rule as one above the free money. The
/// error's own text is never shown; the caller logs it.
String goalAllocationErrorText(
  PrudentLocalizations t,
  ZenError error, {
  required GoalAllocationKind kind,
  required bool freeMoneyLeavesOut,
}) {
  final rule = failureRule(error);
  return switch (failureCode(error)) {
    'conflict' when rule == _wrongStateRule => t.goalAllocationWrongState,
    'conflict' when rule == _tooLittleRule => t.goalAllocationTooLittle,
    'conflict' when rule == _freeMoneyRule =>
      freeMoneyLeavesOut ? t.goalAllocationFreeUnsettled : t.goalAllocationOverFree,
    'conflict' when rule == null => switch (kind) {
      GoalAllocationKind.GOAL_ALLOCATION_KIND_ALLOCATE => t.goalAllocateRefused,
      GoalAllocationKind.GOAL_ALLOCATION_KIND_WITHDRAW => t.goalWithdrawRefused,
      _ => t.goalMoveRefused,
    },
    'conflict' => t.goalAllocationChanged,
    'invalid' => t.goalAllocationInvalid,
    'not_found' => t.goalGone,
    FailureCodes.network => t.goalAllocationUnanswered,
    _ => t.goalAllocationFailed,
  };
}
