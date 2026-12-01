import 'package:zen_core/zen_core.dart';

import '../failure_code.dart';
import '../l10n/generated/prudent_localizations.dart';

/// Why the data copy could not be made, in the user's language (ADR-147). The error's own text is
/// never shown; the caller logs it.
String exportErrorText(PrudentLocalizations t, ZenError error) => switch (failureCode(error)) {
  FailureCodes.network => t.privacyExportUnanswered,
  _ => t.privacyExportFailed,
};
