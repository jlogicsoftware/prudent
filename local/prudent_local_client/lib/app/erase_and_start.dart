import 'dart:io';

import 'package:prudent_ui/log_failure.dart';
import 'package:zen_core/zen_core.dart';
import 'package:zen_store/zen_store.dart';

/// The person's own step after a store that cannot be opened (ADR-100 T9, T10): this device's copy
/// is erased, never automatically, and the app opens again, empty, to sync back what the other
/// devices hold. The key goes with the files, so a new one is made beside an empty directory only.
///
/// [start] runs only once the erase has gone through. A failed erase is logged and returned, never
/// treated as done: starting again then would open whatever is left of the old files, and the
/// person would be told nothing (jlogicsoftware/prudent#321). [directory] names the store's
/// directory; failing to name it is a failed erase as well.
Future<ZenResult<void>> eraseAndStart({
  required Future<Directory> Function() directory,
  required Future<void> Function() start,
}) async {
  final ZenResult<void> erased;
  try {
    erased = await ZenStore.erase(await directory());
  } on Exception catch (e, stack) {
    // The platform could not say where the store is (no support directory): nothing was erased.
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
  await start();
  return const ZenResult.ok(null);
}
