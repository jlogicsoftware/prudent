import 'package:zen_core/zen_core.dart';

import '../failure_code.dart';
import '../l10n/generated/prudent_localizations.dart';

/// Prudent Local's rule for a slot that already has a reset in effect.
const _alreadyResetRule = '6.9';

/// Prudent Local's rule for a carry-over that leaves out changes two devices disagree about, or that
/// changed while the reset was being written.
const _unsettledRule = '6.12';

/// Why resetting a carry-over failed, in the user's language (ADR-147). The server's only 409 is a
/// slot that already has a reset in effect and carries no rule. The error's own text is never
/// shown; the caller logs it.
String budgetResetErrorText(PrudentLocalizations t, ZenError error) {
  if (isRecordInConflict(error)) return t.budgetInConflict;
  final rule = failureRule(error);
  return switch (failureCode(error)) {
    'invalid' => t.budgetResetInvalid,
    'conflict' when rule == null || rule == _alreadyResetRule => t.budgetResetAlready,
    'conflict' when rule == _unsettledRule => t.budgetResetUnsettled,
    'conflict' => t.budgetChanged,
    'not_found' => t.budgetCategoryGone,
    FailureCodes.network => t.budgetResetUnanswered,
    _ => t.budgetResetFailed,
  };
}
