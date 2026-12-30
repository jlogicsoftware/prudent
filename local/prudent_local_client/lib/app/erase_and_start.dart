import 'dart:io';

import 'package:prudent_ui/getting_started/persisted_getting_started.dart';
import 'package:prudent_ui/log_failure.dart';
import 'package:zen_core/zen_core.dart';
import 'package:zen_store/zen_store.dart';

/// The `internalData['code']` of a failure that came after the erase went through: this device's
/// copy is gone, and the app could not open again. The page says that, not "could not be erased".
const String startAfterEraseFailedCode = 'start_after_erase_failed';

/// The person's own step after a store that cannot be opened (ADR-100 T9, T10): this device's copy
/// is erased, never automatically, and the app opens again, empty, to sync back what the other
/// devices hold. The key goes with the files, so a new one is made beside an empty directory only.
///
/// [start] runs only once the erase has gone through. A failed erase is logged and returned, never
/// treated as done: starting again then would open whatever is left of the old files, and the
/// person would be told nothing (jlogicsoftware/prudent#321). [directory] names the store's
/// directory; failing to name it is a failed erase as well.
///
/// Anything [directory] or the erase throws is a failed erase, an `Error` too: this runs from a
/// button, where an escaped throw is seen by no one, and what the person needs to know is only that
/// nothing was erased. It is logged with its stack at the severe level, not swallowed. A throw from
/// [start] comes after the erase and is a different failure ([startAfterEraseFailedCode]): the copy
/// is gone, so it is never reported as an erase that failed.
///
/// The getting-started guide ends with the copy it was started over (ADR-196). A preference that
/// cannot be written is logged and does not keep the app from starting.
Future<ZenResult<void>> eraseAndStart({
  required Future<Directory> Function() directory,
  required Future<void> Function() start,
}) async {
  final ZenResult<void> erased;
  try {
    erased = await ZenStore.erase(await directory());
  } on Object catch (e, stack) {
    // The platform could not say where the store is (no support directory), or the erase threw:
    // nothing is known to be erased.
    final error = ZenStorageError(
      'Cannot find the store to erase: $e',
      stackTrace: stack,
    );
    logFailure('Erasing this device\'s copy failed.', error);
    return ZenResult.err(error);
  }
  if (erased case ZenFailure(:final error)) {
    logFailure('Erasing this device\'s copy failed.', error);
    return erased;
  }
  try {
    await endPersistedGettingStarted();
  } on Object catch (e, stack) {
    logFailure(
      'The getting-started guide could not be ended.',
      ZenUnknownError('$e', stackTrace: stack),
    );
  }
  try {
    await start();
  } on Object catch (e, stack) {
    final error = ZenUnknownError(
      'This device\'s copy was erased, but the app could not start again: $e',
      internalData: const {'code': startAfterEraseFailedCode},
      stackTrace: stack,
    );
    logFailure('Starting again after the erase failed.', error);
    return ZenResult.err(error);
  }
  return const ZenResult.ok(null);
}
