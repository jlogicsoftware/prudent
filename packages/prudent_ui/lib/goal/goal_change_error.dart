import 'package:zen_core/zen_core.dart';

import '../failure_code.dart';
import '../l10n/generated/prudent_localizations.dart';

/// Prudent Local's rule for "this goal still holds money, so it cannot be archived".
const _holdsMoneyRule = '6.16';

/// Why completing, archiving or reactivating a goal failed, in the user's language (ADR-147).
/// [archiving] matters for the server's 409, which carries no rule: for an archive it is usually
/// money left in the envelope, otherwise the goal is no longer in the state the screen showed. The
/// error's own text is never shown; the caller logs it.
String goalChangeErrorText(PrudentLocalizations t, ZenError error, {required bool archiving}) {
  if (isRecordInConflict(error)) return t.goalInConflict;
  final rule = failureRule(error);
  return switch (failureCode(error)) {
    'conflict' when rule == _holdsMoneyRule => t.goalArchiveHoldsMoney,
    'conflict' when rule == null && archiving => t.goalArchiveRefused,
    'conflict' => t.goalChangeRefused,
    'not_found' => t.goalGone,
    FailureCodes.network => t.goalChangeUnanswered,
    _ => t.goalActionFailed,
  };
}
