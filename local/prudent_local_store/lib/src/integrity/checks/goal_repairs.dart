import 'package:fixnum/fixnum.dart';
import 'package:prudent_local_core/prudent_local_core.dart';
import 'package:zen_core/zen_core.dart';

import '../../../generated/prudent_local/v1/store.pb.dart';
import '../../derived_ids.dart';
import '../../prudent_local_store.dart';
import '../../recorded_order.dart';
import '../../write_expect.dart';
import '../integrity_issue.dart';

/// The repairs of the envelope checks (ADR-116, ADR-120). Each writes through [PrudentLocalStore]'s
/// rules **and** carries a precondition the store runs inside the write's turn (jZenDev/jZen#251):
/// the state the issue was read from must still be the state it is applied to.
///
/// **A compensating entry is the same record on every device** (ADR-120). Both people may see one
/// issue and both choose its repair before either device has the other's; with a random id each
/// would write an entry, and a deficit of 500 made good twice ends 500 *above* zero — money set
/// aside that nobody put there. So its id is derived from the goal, the repair and the exact entries
/// it compensates ([DerivedIds.goalRepair]), and every other field is a function of those entries:
/// the amount, a time just after the latest of them, a place in the history above all of them
/// ([RecordedOrder], ADR-141), and no author (who chose it is a device, and two devices' names would
/// conflict). Two devices that read the same entries write the same bytes,
/// which merge as one record. Devices that read *different* entries write two records; each lists
/// what it compensated (`compensates`), so `RepairsMadeApartCheck` finds the pair and undoes the
/// overshoot.
///
/// **The repairs bypass the ledger's state rules on purpose.** A withdrawal from an archived goal,
/// or an allocation above free money, is refused to a person (ADR-050, ADR-051); a repair restores an
/// invariant a merge broke, so it writes through the store's structural rules only. Routing it through
/// `Ledger.createGoalAllocation` would refuse exactly the repairs that are needed.
abstract final class GoalRepairs {
  /// The entries that put money into or took it out of [goalId], from [entries].
  static List<GoalAllocation> entriesOf(Iterable<GoalAllocation> entries, String goalId) => [
    for (final e in entries)
      if ((e.hasSourceGoalId() && e.sourceGoalId == goalId) ||
          (e.hasTargetGoalId() && e.targetGoalId == goalId))
        e,
  ];

  /// What [entry] adds to [goalId]'s envelope: its amount when it targets the goal, minus it when it
  /// takes from it, nothing otherwise.
  static int signedFor(GoalAllocation entry, String goalId) {
    var out = 0;
    if (entry.hasTargetGoalId() && entry.targetGoalId == goalId) out += entry.amountMinor.toInt();
    if (entry.hasSourceGoalId() && entry.sourceGoalId == goalId) out -= entry.amountMinor.toInt();
    return out;
  }

  /// An entry of [kind] and [amount] for [goal] that compensates exactly [read] — the entries the issue
  /// was computed from — written once, and only while what the issue was read from is unchanged:
  /// the goal's entries are still exactly [read]; or, for an undo, which leaves a person's own entries
  /// alone ([repairsOnly]), its [RepairedEntries] are.
  static IntegrityAction compensate(
    PrudentLocalStore store, {
    required String code,
    required Goal goal,
    required AllocationKind kind,
    required int amount,
    required List<GoalAllocation> read,
    bool repairsOnly = false,
  }) {
    final ids = {for (final e in read) e.id};
    final latest = read.map((e) => e.createdAtMs).reduce((a, b) => a > b ? a : b);
    final entry = GoalAllocation(
      id: DerivedIds.goalRepair(goal.id, code, ids),
      kind: kind,
      currency: goal.currency,
      amountMinor: Int64(amount),
      createdAtMs: latest + 1,
      // From the entries read and no others: the whole history differs between devices.
      recordedOrder: Int64(RecordedOrder.after(read, (latest + 1).toInt())),
      compensates: ids.toList()..sort(),
    );
    if (kind == AllocationKind.ALLOCATION_KIND_ALLOCATE) {
      entry.targetGoalId = goal.id;
    } else {
      entry.sourceGoalId = goal.id;
    }
    return IntegrityAction.now(
      code,
      () => store.addGoalAllocation(
        entry,
        expect: (current) {
          if (current != null) return const ZenValidationError('This repair is already written.');
          return switch (store.goalAllocations.list()) {
            ZenFailure(:final error) => error,
            ZenSuccess(:final data) =>
              _sameIds(
                    repairsOnly ? RepairedEntries.of(data, goal.id).held : entriesOf(data, goal.id),
                    ids,
                  )
                  ? null
                  : const ZenConflictError(
                      "The goal's envelope changed since this was shown; look at it again.",
                    ),
          };
        },
      ),
    );
  }

  /// The repair [code] while an entry that a repair of the goal lists has not arrived (ADR-186): it is
  /// offered, so the break stays in the list, and it writes nothing. Its amount would be wrong by what
  /// is missing, and the entry it wrote would say that it had settled the rest. It stays refused when
  /// the entry arrives after it was shown: the person looks again and is offered the right amount.
  static IntegrityAction notYet(String code) =>
      IntegrityAction.now(code, () async => ZenResult.err(IntegrityRefusals.issueGoneError));

  /// Makes [goal] active again — only if it is still exactly the archived goal the issue was read
  /// from, so an edit another device made in between is never written back over.
  static IntegrityAction reactivate(
    PrudentLocalStore store,
    Goal goal,
    int Function() now,
  ) => IntegrityAction.now(
    'reactivate_goal',
    () => store.putGoal(
      goal.deepCopy()
        ..status = GoalState.GOAL_STATE_ACTIVE
        ..statusChangedAtMs = Int64(now()),
      // A goal is never deleted (ADR-049), so `gone` cannot happen; it answers as `changed` does.
      expect: WriteExpects.asRead(goal, gone: _goalChanged, changed: _goalChanged),
    ),
  );

  static ZenError _goalChanged() =>
      const ZenConflictError('This goal changed since this was shown; look at it again.');

  static bool _sameIds(List<GoalAllocation> entries, Set<String> ids) =>
      entries.length == ids.length && entries.every((e) => ids.contains(e.id));
}

/// A goal's repairs and every entry they list (ADR-186): what `RepairsMadeApartCheck` holds to zero.
final class RepairedEntries {
  /// Those this device holds.
  final List<GoalAllocation> held;

  /// Whether a repair lists an entry this device does not hold: a sync has delivered only part of the
  /// history, so no sum of it is right, and no repair may be computed from it.
  final bool incomplete;

  /// The ids of the repairs no other repair lists, sorted. Repairs made one after another are a chain
  /// with one last link; two or more were made apart.
  final List<String> latest;

  /// What [held] adds up to. Every repair brings what it lists to zero, so it is zero unless repairs
  /// were made apart; it means nothing while [incomplete].
  final int sum;

  const RepairedEntries._(this.held, this.incomplete, this.latest, this.sum);

  factory RepairedEntries.of(Iterable<GoalAllocation> entries, String goalId) {
    final ofGoal = GoalRepairs.entriesOf(entries, goalId);
    final listed = {for (final e in ofGoal) ...e.compensates};
    final repairs = {
      for (final e in ofGoal)
        if (e.compensates.isNotEmpty) e.id,
    };
    final ids = repairs.union(listed);
    final held = [
      for (final e in ofGoal)
        if (ids.contains(e.id)) e,
    ];
    return RepairedEntries._(
      held,
      held.length < ids.length,
      repairs.difference(listed).toList()..sort(),
      held.fold(0, (sum, e) => addExact(sum, GoalRepairs.signedFor(e, goalId))),
    );
  }

  /// Whether `RepairsMadeApartCheck` lists these: they do not add up to zero, or, while the sum is not
  /// known, two of them were made apart.
  bool get madeApart => incomplete ? latest.length > 1 : sum != 0;

  /// What an envelope of [amount] will hold once the overshoot listed beside it is undone: the entries no
  /// repair has read. An envelope check lists its own break only if this is one too. Otherwise the undo
  /// comes first, and a repair of the whole envelope beside it would be a second entry for one
  /// difference, or would fill it with what a person has put in since; a break of the other kind that
  /// the undo leaves is listed then. While [incomplete] nothing can be undone, so it is [amount], and
  /// both are listed.
  int leftOnceUndone(int amount) => incomplete ? amount : subtractExact(amount, sum);
}
