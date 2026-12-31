import 'package:prudent_local_core/prudent_local_core.dart';
import 'package:zen_core/zen_core.dart';

import '../prudent_local_store.dart';
import 'checks/account_number_lost_check.dart';
import 'checks/archived_goal_money_check.dart';
import 'checks/category_kind_check.dart';
import 'checks/correction_intent_check.dart';
import 'checks/dangling_reference_check.dart';
import 'checks/default_account_check.dart';
import 'checks/duplicate_account_number_check.dart';
import 'checks/entries_missing_check.dart';
import 'checks/envelope_below_zero_check.dart';
import 'checks/held_currency_check.dart';
import 'checks/repairs_made_apart_check.dart';
import 'checks/live_reset_slot_check.dart';
import 'checks/moved_and_kept_check.dart';
import 'checks/moved_rows_gone_check.dart';
import 'checks/occurrence_skipped_and_paid_check.dart';
import 'integrity_issue.dart';
import 'store_snapshot.dart';

/// One rule across records that a merge can break (finding F-05). The extension point of the runner:
/// each unit that owns such a rule adds a check, and the runner never needs to change.
///
/// A check reads; it never writes. What it finds, it returns as [IntegrityIssue]s whose actions write
/// through [store] only when the person chooses them.
abstract interface class IntegrityCheck {
  /// Short, stable, for logs and tests (`dangling_references`).
  String get name;

  /// Every issue this rule finds in [snapshot], as the store stands now.
  Iterable<IntegrityIssue> check(StoreSnapshot snapshot, PrudentLocalStore store);
}

/// Re-evaluates every rule across records after each change to the store — a sync that merged
/// something, or a write on this device — and lists what fails, with its actions (ADR-102 D6). It
/// fixes nothing on its own.
///
/// The list reaches the person through `zen_ui_store`'s app issues beside the store's conflicts
/// (jZenDev/jZen#233, consumed from jZen PR #242): the Local app passes
/// `ZenIssueSource(issues: () => runner.evaluate() mapped to ZenIssues)`, which the banner and the
/// conflict list call whenever the store changes. That wiring needs Flutter, so it is the app's
/// (unit 9); this package is pure Dart.
///
/// [evaluate] reads the store's in-memory records afresh on every call. It keeps no answer between
/// calls: the store announces a change on a stream, after the write that caused it has returned, so a
/// kept answer could be read stale in between — and a stale "no issues" is the one answer this must
/// never give.
final class IntegrityRunner {
  /// The checks of the store model itself (unit 4). Units 5–8 append theirs.
  static final List<IntegrityCheck> storeModelChecks = List.unmodifiable(<IntegrityCheck>[
    const DanglingReferenceCheck(),
    const DefaultAccountCheck(),
    const HeldCurrencyCheck(),
    const CategoryKindCheck(),
    const DuplicateAccountNumberCheck(),
    const AccountNumberLostCheck(),
    const LiveResetSlotCheck(),
  ]);

  /// The ledger's checks (unit 5, ADR-113; [MovedAndKeptCheck], ADR-199).
  static final List<IntegrityCheck> ledgerChecks = List.unmodifiable(<IntegrityCheck>[
    const CorrectionIntentCheck(),
    const MovedAndKeptCheck(),
  ]);

  /// The checks of budgets and goals (unit 6a). The third of its rules a merge can break — two live
  /// resets for one slot — is the store model's [LiveResetSlotCheck].
  static final List<IntegrityCheck> goalChecks = List.unmodifiable(<IntegrityCheck>[
    const EnvelopeBelowZeroCheck(),
    const ArchivedGoalMoneyCheck(),
    const RepairsMadeApartCheck(),
    const EntriesMissingCheck(),
  ]);

  /// The plan checks (unit 6b, ADR-119).
  static final List<IntegrityCheck> planChecks = List.unmodifiable(<IntegrityCheck>[
    const OccurrenceSkippedAndPaidCheck(),
  ]);

  /// The check of moves from two exports of one history (ADR-198).
  static final List<IntegrityCheck> moveChecks = List.unmodifiable(<IntegrityCheck>[
    const MovedRowsGoneCheck(),
  ]);

  /// Every check that exists so far, which is what the Local app runs.
  static final List<IntegrityCheck> allChecks = List.unmodifiable(<IntegrityCheck>[
    ...storeModelChecks,
    ...ledgerChecks,
    ...goalChecks,
    ...planChecks,
    ...moveChecks,
  ]);

  final PrudentLocalStore store;
  final List<IntegrityCheck> checks;

  /// Evaluates [checks] over [store] (by default [allChecks]). Check names must be unique.
  IntegrityRunner(this.store, {List<IntegrityCheck>? checks})
    : checks = List.unmodifiable(checks ?? allChecks) {
    final names = this.checks.map((c) => c.name).toList();
    if (names.toSet().length != names.length) {
      throw ArgumentError.value(names, 'checks', 'name a check twice');
    }
  }

  /// Every issue the store breaks now, ordered by id; or the store's error when a record cannot be
  /// read, or an error when a figure leaves the 64-bit range, neither of which is ever reported as
  /// "no issues".
  ZenResult<List<IntegrityIssue>> evaluate() {
    final StoreSnapshot snapshot;
    switch (StoreSnapshot.read(store)) {
      case ZenSuccess(:final data):
        snapshot = data;
      case ZenFailure(:final error):
        return ZenResult.err(error);
    }
    final found = <String, IntegrityIssue>{};
    try {
      for (final check in checks) {
        for (final issue in check.check(snapshot, store)) {
          if (found.containsKey(issue.id)) {
            throw StateError(
              'check ${check.name} reported ${issue.id}, which another check reported',
            );
          }
          found[issue.id] = issue;
        }
      }
    } on MoneyOverflow catch (overflow) {
      return ZenResult.err(ZenUnknownError('A figure left the 64-bit range ($overflow).'));
    }
    final ids = found.keys.toList()..sort();
    return ZenResult.ok(List.unmodifiable([for (final id in ids) found[id]!]));
  }

  /// Fires after the store changed, when [evaluate] may answer differently.
  Stream<void> get changes => store.zen.changes.map((_) {});
}
