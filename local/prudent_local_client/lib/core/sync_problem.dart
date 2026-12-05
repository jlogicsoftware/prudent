/// Why sync is off when no transport could be started, kept as a kind and not as the error's text:
/// the text is English and meant for whoever builds the app (ADR-162, ADR-147), and the person
/// reads a sentence in their own language chosen by this kind (`SyncStatusSlot`, `SyncScreen`). The
/// kind is only the error's class, an approximation until jZen gives a code (jZenDev/jZen#337).
enum SyncProblem {
  /// The build's combination is refused (an unsupported platform, a development define in a release
  /// build) or the transport was not given what it needs: a [ZenValidationError] from the starter.
  /// Nothing the person can change; the data on this device is not affected.
  refusedByBuild,

  /// The transport failed to start for another reason. A later launch tries again.
  couldNotStart,
}
