import 'package:zen_core/zen_core.dart';

import '../failure_code.dart';
import '../l10n/generated/prudent_localizations.dart';

/// Why creating or editing a goal failed, in the user's language (ADR-147). The server refuses an
/// edit with 409 only for an archived goal. Prudent Local refuses it for that and for a goal changed
/// meanwhile, under one rule, so its sentence names both. The error's own text is never shown; the
/// caller logs it.
String goalSaveErrorText(PrudentLocalizations t, ZenError error) {
  if (isRecordInConflict(error)) return t.goalInConflict;
  return switch (failureCode(error)) {
    'invalid' => t.goalSaveInvalid,
    'conflict' when failureRule(error) == null => t.goalSaveArchived,
    'conflict' => t.goalSaveChanged,
    'not_found' => t.goalGone,
    FailureCodes.network => t.goalSaveUnanswered,
    _ => t.goalSaveFailed,
  };
}
