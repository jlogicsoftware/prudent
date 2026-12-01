import 'package:zen_core/zen_core.dart';

import '../failure_code.dart';
import '../l10n/generated/prudent_localizations.dart';

/// Prudent Local's rule for "a plan still names this account". The server sends no rule: with
/// `deleteRecords=true` a plan is the only thing it refuses a delete with 409 for.
const _hasPlansRule = '5.11';

/// Prudent Local's rule for "this changed on another device while it was being saved".
const _changedMeanwhileRule = 'X.7';

/// Why deleting an account with its transactions failed, in the user's language, and what to do
/// about it where the person can act (jlogicsoftware/prudent#322). The sentence is chosen by the
/// failure's code; the exception's own text is English, can name a record by its internal id, and is
/// never shown. The caller logs it.
///
/// A record in conflict is the one failure with no code: Prudent Local's store refuses the write
/// with its own [ZenConflictError]. The server's refusals always carry a code.
///
/// "Nothing was deleted" is said only where that is known. A request that got no answer, or a
/// failure not recognised here, may have deleted the account.
String accountDeleteErrorText(PrudentLocalizations t, ZenError error) {
  final code = failureCode(error);
  if (code == null) {
    return error is ZenConflictError ? t.accountDeleteInConflict : t.accountDeleteFailed;
  }
  final Object? rule = error.internalData?['rule'];
  return switch (code) {
    'conflict' when rule == null || rule == _hasPlansRule => t.accountDeleteHasPlans,
    'conflict' when rule == _changedMeanwhileRule => t.accountDeleteChanged,
    'not_found' => t.accountDeleteGone,
    FailureCodes.network => t.accountDeleteUnanswered,
    _ => t.accountDeleteFailed,
  };
}
