import 'dart:developer' as developer;

import 'package:zen_core/zen_core.dart';

import 'l10n/generated/prudent_localizations.dart';
import 'log_failure.dart';

/// Why saving a record, a transfer or a category failed, in the user's language (ADR-147). The
/// sentence tells the user to check the list first, because a request that got no answer may
/// still have been carried out. The error's own text is never shown: a [ZenError] is logged, and
/// anything else is logged by its type only, as its text could carry what the user typed.
String recordSaveErrorText(PrudentLocalizations t, Object error) {
  _log('Saving a record failed.', error);
  return t.recordSaveFailed;
}

String transferSaveErrorText(PrudentLocalizations t, Object error) {
  _log('Saving a transfer failed.', error);
  return t.transferSaveFailed;
}

String categorySaveErrorText(PrudentLocalizations t, Object error) {
  _log('Saving a category failed.', error);
  return t.categorySaveFailed;
}

void _log(String message, Object error) {
  if (error is ZenError) {
    logFailure(message, error);
  } else {
    developer.log(
      '$message (${error.runtimeType}).',
      name: 'prudent',
      level: 1000,
    );
  }
}
