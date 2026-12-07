import 'package:zen_core/zen_core.dart';
import 'package:zen_store/zen_store.dart';

/// Why sync is off when no transport could be started, kept as a kind and not as the error's text:
/// the text is English and meant for whoever builds the app (ADR-162, ADR-147), and the person
/// reads a sentence in their own language chosen by this kind (`SyncStatusSlot`, `SyncScreen`). The
/// kind comes from the code jZen puts on every start failure ([ZenSyncStartCode], jZenDev/jZen#337).
enum SyncProblem {
  /// This build cannot sync: the combination is refused, or the app is not signed for CloudKit.
  /// Nothing the person can change; the data on this device is not affected.
  refusedByBuild,

  /// The sync key kept on this device is damaged. The person pairs the device again, which
  /// `SharedFolderControls` offers while this is the problem.
  keyDamaged,

  /// The transport cannot run on this device. A restart alone does not help.
  unavailable,

  /// The transport failed to start for another reason. A later launch tries again.
  couldNotStart;

  /// The kind of [error], a failure of `ZenSync.start`.
  static SyncProblem of(ZenError error) => switch (ZenSyncStartCode.of(error)) {
    ZenSyncStartCode.refusedByBuild ||
    ZenSyncStartCode.cloudKitNotEntitled => refusedByBuild,
    ZenSyncStartCode.keyInvalid => keyDamaged,
    ZenSyncStartCode.unavailable => unavailable,
    // No code, or `needsFolder`, which cannot happen here: `LocalSession` always passes a folder,
    // and one not chosen yet is a status of the running transport.
    _ => couldNotStart,
  };
}
