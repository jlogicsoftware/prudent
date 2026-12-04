import 'package:zen_core/zen_core.dart';

import '../failure_code.dart';
import '../l10n/generated/prudent_localizations.dart';

/// Why removing a budget failed, in the user's language (ADR-147). Both the server and Prudent Local
/// answer 404 for a slot with no budget, which is also what a budget removed on another device
/// looks like; Prudent Local refuses with a 409 a slot that changed after it was read. The error's
/// own text is never shown; the caller logs it.
String budgetRemoveErrorText(PrudentLocalizations t, ZenError error) {
  if (isRecordInConflict(error)) return t.budgetInConflict;
  return switch (failureCode(error)) {
    'not_found' => t.budgetRemoveGone,
    'conflict' => t.budgetChanged,
    FailureCodes.network => t.budgetRemoveUnanswered,
    _ => t.budgetRemoveFailed,
  };
}
