/// Where this device is with the getting-started guide on Overview (ADR-195).
enum GettingStartedStage {
  /// The guide has not been used: it is shown only while there is no account, so a ledger that
  /// already has one (an existing user, a second device after a sync, data moved in) never sees it.
  unseen,

  /// The first account was added here, so the guide stays for the optional steps until it is hidden.
  active,

  /// The person hid it. Overview never shows it again on this device; Settings still opens the steps.
  hidden,
}
