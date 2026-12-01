import 'package:zen_core/zen_core.dart';

import '../failure_code.dart';
import '../l10n/generated/prudent_localizations.dart';

/// How the server's 400 for "the balance entered is the balance the account has" ends
/// (`CorrectionResource`). That 400 shares its code with every other refusal of a correction, so
/// the code alone cannot say there was nothing to correct.
const correctionNothingToCorrectMessage = '; there is nothing to correct.';

/// Prudent Local's rule for the same refusal.
const _nothingToCorrectRule = '5.34';

/// Prudent Local's rule for a correction's date and, with a 409, for a balance that leaves out
/// changes two devices disagree about.
const _unsettledBalanceRule = '5.33';

/// Why a balance correction failed, in the user's language (ADR-147). The error's own text is never
/// shown; the caller logs it.
String correctionErrorText(PrudentLocalizations t, ZenError error) {
  if (isRecordInConflict(error)) return t.correctionsInConflict;
  final rule = failureRule(error);
  return switch (failureCode(error)) {
    'invalid'
        when rule == _nothingToCorrectRule ||
            (rule == null && error.message.endsWith(correctionNothingToCorrectMessage)) =>
      t.correctionsAlreadyBalanced,
    'invalid' => t.correctionsRefused,
    'conflict' when rule == _unsettledBalanceRule => t.correctionsInConflict,
    FailureCodes.network => t.correctionsUnanswered,
    _ => t.correctionsFailed,
  };
}
