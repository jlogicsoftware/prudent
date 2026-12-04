import 'package:zen_core/zen_core.dart';

import '../failure_code.dart';
import '../l10n/generated/prudent_localizations.dart';

/// Why deleting a planned transaction failed, in the user's language (ADR-147). The error's own text
/// is never shown; the caller logs it.
String planDeleteErrorText(PrudentLocalizations t, ZenError error) {
  if (isRecordInConflict(error)) return t.planInConflict;
  return switch (failureCode(error)) {
    'conflict' => t.planDeleteChanged,
    'not_found' => t.planGone,
    FailureCodes.network => t.planDeleteUnanswered,
    _ => t.planDeleteFailed,
  };
}
