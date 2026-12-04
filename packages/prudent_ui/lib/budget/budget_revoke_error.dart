import 'package:zen_core/zen_core.dart';

import '../failure_code.dart';
import '../l10n/generated/prudent_localizations.dart';

/// Why taking a carry-over reset back failed, in the user's language (ADR-147). A 409 means the
/// reset was already taken back, on the server and in Prudent Local alike. The error's own text is
/// never shown; the caller logs it.
String budgetRevokeErrorText(PrudentLocalizations t, ZenError error) {
  if (isRecordInConflict(error)) return t.budgetInConflict;
  return switch (failureCode(error)) {
    'conflict' => t.budgetRevokeAlready,
    'not_found' => t.budgetRevokeGone,
    FailureCodes.network => t.budgetRevokeUnanswered,
    _ => t.budgetRevokeFailed,
  };
}
