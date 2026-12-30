/// Where this device is with the getting-started guide on Overview (ADR-196).
enum GettingStartedStage {
  /// The guide has not been used: it is shown only while there is no account, so a ledger that
  /// already has one (an existing user, a second device after a sync, data moved in) never sees it.
  unseen,

  /// The first account was added here, so the guide stays for the optional steps until it is hidden.
  /// It goes back to [unseen] when the person signs out, when a launch cannot confirm their session
  /// (having no network counts), when an email link signs in someone else, and when this device's
  /// copy is erased.
  active,

  /// The person hid it. Overview never shows it again on this device; Settings still opens the steps.
  hidden,
}
