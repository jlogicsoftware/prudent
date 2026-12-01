import 'package:zen_core/zen_core.dart';

import '../failure_code.dart';
import '../l10n/generated/prudent_localizations.dart';

/// Prudent Local's rule for confirming under an archived category.
const _categoryArchivedRule = '5.20';

/// Prudent Local's rule for an occurrence that cannot move to the state asked for, and for one two
/// devices disagree about.
const _occurrenceStateRule = '6.37';

/// Why confirming, skipping or restoring a planned transaction failed, in the user's language
/// (ADR-147). [confirming] matters for the server's 409, which carries no rule and for a
/// confirmation can also mean an archived category. The error's own text is never shown; the caller
/// logs it.
String occurrenceChangeErrorText(
  PrudentLocalizations t,
  ZenError error, {
  required bool confirming,
}) {
  if (isRecordInConflict(error)) return t.occurrenceInConflict;
  final rule = failureRule(error);
  return switch (failureCode(error)) {
    'conflict' when rule == _categoryArchivedRule => t.occurrenceCategoryArchived,
    'conflict' when rule == _occurrenceStateRule => t.occurrenceResolvedOrInConflict,
    'conflict' when rule == null && confirming => t.occurrenceConfirmRefused,
    'conflict' => t.occurrenceChanged,
    'invalid' when confirming => t.occurrenceConfirmInvalid,
    'not_found' => t.occurrenceGone,
    FailureCodes.network => t.occurrenceUnanswered,
    _ => t.occurrenceActionFailed,
  };
}
