import 'package:zen_core/zen_core.dart';

import '../failure_code.dart';
import '../l10n/generated/prudent_localizations.dart';

/// Prudent Local's rule for a plan whose category is archived (a conflict), as the server's 409 for
/// the same thing carries none.
const _planRule = '6.29';

/// Why creating or editing a planned transaction failed, in the user's language (ADR-147). A 409 is
/// an archived category on the server, and on Prudent Local that or a change made on another device
/// meanwhile, told apart by the rule. The error's own text is never shown; the caller logs it.
String planSaveErrorText(PrudentLocalizations t, ZenError error) {
  if (isRecordInConflict(error)) return t.planInConflict;
  final rule = failureRule(error);
  return switch (failureCode(error)) {
    'invalid' => t.planSaveInvalid,
    'conflict' when rule == null || rule == _planRule => t.planSaveCategoryArchived,
    'conflict' => t.planSaveChanged,
    'not_found' => t.planGone,
    FailureCodes.network => t.planSaveUnanswered,
    _ => t.planSaveFailed,
  };
}
