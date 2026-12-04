import 'package:zen_core/zen_core.dart';

import '../failure_code.dart';
import '../l10n/generated/prudent_localizations.dart';

/// Prudent Local's rule for "this category is archived and the slot has no budget yet".
const _archivedRule = '6.4';

/// Prudent Local's rule for a budget slot that changed (409) or was deleted (404) on another device
/// after it was read.
const _slotChangedRule = '6.1';

/// Why setting a budget failed, in the user's language (ADR-147). The server's only 409 here is the
/// archived category and it carries no rule; Prudent Local gives that one a rule and refuses a slot
/// another device changed meanwhile under another. The error's own text is never shown; the caller
/// logs it.
String budgetSaveErrorText(PrudentLocalizations t, ZenError error) {
  if (isRecordInConflict(error)) return t.budgetInConflict;
  final rule = failureRule(error);
  return switch (failureCode(error)) {
    'invalid' => t.budgetSaveInvalid,
    'conflict' when rule == null || rule == _archivedRule => t.budgetSaveArchived,
    'conflict' when rule == _slotChangedRule || rule == changedMeanwhileRule => t.budgetChanged,
    'not_found' when rule == _slotChangedRule => t.budgetChanged,
    'not_found' => t.budgetCategoryGone,
    FailureCodes.network => t.budgetSaveUnanswered,
    _ => t.budgetSaveFailed,
  };
}
