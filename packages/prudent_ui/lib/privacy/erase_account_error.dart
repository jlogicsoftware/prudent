import 'package:zen_core/zen_core.dart';

import '../failure_code.dart';
import '../l10n/generated/prudent_localizations.dart';

/// Why erasing the account failed, in the user's language (ADR-147). Only the server's app shows
/// this form. Its two refusals delete nothing: `invalid` is an address that is not the account's,
/// and `unavailable` a sign-in record that could not be deleted (ADR-075). Anything else may have
/// deleted the data, so it does not say nothing happened. The error's own text is never shown; the
/// caller logs it.
String eraseAccountErrorText(PrudentLocalizations t, ZenError error) =>
    switch (failureCode(error)) {
      'invalid' => t.privacyEraseWrongEmail,
      'unavailable' => t.privacyEraseUnavailable,
      FailureCodes.network => t.privacyEraseUnanswered,
      _ => t.privacyEraseFailed,
    };
