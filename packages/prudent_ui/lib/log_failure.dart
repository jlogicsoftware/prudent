import 'dart:developer' as developer;

import 'package:zen_core/zen_core.dart';

/// Records a refused or failed action for whoever is debugging. The screen shows a localized
/// sentence instead: the error's own text is English and can name a record by its internal id.
void logFailure(String message, ZenError error) => developer.log(
  message,
  name: 'prudent',
  level: 1000,
  error: error,
  stackTrace: error.stackTrace,
);
