import 'package:zen_core/zen_core.dart';

import '../failure_code.dart';
import '../l10n/generated/prudent_localizations.dart';

/// Prudent Local's rule for an occurrence two devices disagree about, the one 6.37 refusal marking a
/// reminder read or unread can get.
const _unsettledRule = '6.37';

/// Why marking a reminder failed, in the user's language (ADR-147). A `conflict` that is neither a
/// disagreement between devices nor a change made meanwhile means the reminder has ended, as does a
/// `not_found`. The error's own text is never shown; the caller logs it.
String reminderChangeErrorText(PrudentLocalizations t, ZenError error) {
  if (isRecordInConflict(error)) return t.reminderInConflict;
  final rule = failureRule(error);
  return switch (failureCode(error)) {
    'conflict' when rule == _unsettledRule => t.reminderInConflict,
    'conflict' when rule == changedMeanwhileRule => t.reminderChanged,
    'conflict' || 'not_found' => t.reminderEnded,
    FailureCodes.network => t.reminderUnanswered,
    _ => t.reminderActionFailed,
  };
}
