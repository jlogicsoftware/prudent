import '../../../generated/prudent_local/v1/store.pb.dart';
import '../../prudent_local_store.dart';
import '../integrity_issue.dart';
import '../integrity_runner.dart';
import '../store_snapshot.dart';
import 'goal_repairs.dart';

/// Envelope repairs made apart, which together overshoot zero (ADR-120).
///
/// A repair entry's id derives from the entries it was computed from, so two devices that read the
/// same entries write one repair. Two devices that read *different* entries — one had a withdrawal
/// the other had not received — each write a repair that brings *their* envelope to zero, and the
/// merged envelope ends beyond it: above zero after two `allocate_deficit`s, money set aside by
/// nobody, which no other check notices, since a positive envelope is a legitimate state.
///
/// **One sum decides** (ADR-186). Each repair lists what it compensated (`GoalAllocation.compensates`)
/// and brings that to zero, so a goal's repairs and everything they list add up to zero. They do not
/// when two repairs were made without seeing each other, whatever kind each is — an undo of an overshoot
/// and a deficit made good can both take out the same 500 — and the difference is the overshoot,
/// undone by **one** compensating entry — never a delete, the history is append-only. That entry lists
/// them all, so the sum is zero again; so does a later repair of the whole envelope.
///
/// **While an entry a repair lists has not arrived, no sum is right** (ADR-186), so no repair of the goal
/// is written ([GoalRepairs.notYet]). Repairs made apart stay listed meanwhile, without an amount.
///
/// **The undo lists those entries and no others** (ADR-185). An entry of a person's own that no repair
/// read is no part of the overshoot: it stays in the goal, and since it is not in the undo's id either,
/// two devices write one undo although only one of them holds that entry.
///
/// **Only repairs are compared** (ADR-184). A person's own `MOVE` or `ALLOCATE` that filled the same
/// deficit on another device is not listed: both entries count, as two people's top-ups do, and a
/// withdrawal takes the extra back (an archived goal's money is `ArchivedGoalMoneyCheck`'s). Nor could
/// it be told from a legitimate later entry: neither is in the repair's `compensates`, and both
/// normally stand above it in the recorded order.
final class RepairsMadeApartCheck implements IntegrityCheck {
  const RepairsMadeApartCheck();

  @override
  String get name => 'repairs_made_apart';

  @override
  Iterable<IntegrityIssue> check(StoreSnapshot snapshot, PrudentLocalStore store) sync* {
    for (final goal in snapshot.goals.values) {
      final repaired = RepairedEntries.of(snapshot.goalAllocations.values, goal.id);
      if (!repaired.madeApart) continue;
      final RepairedEntries(:held, :latest, :incomplete, sum: overshoot) = repaired;
      yield IntegrityIssue(
        code: 'goal.repairs_made_apart',
        collection: 'goal_allocations',
        recordId: latest.first,
        key: latest.join('+'),
        facts: {
          'goalId': goal.id,
          'currency': goal.currency,
          if (!incomplete) 'overshootMinor': '${overshoot.abs()}',
        },
        actions: [
          if (incomplete)
            GoalRepairs.notYet('undo_overshoot')
          else
            GoalRepairs.compensate(
              store,
              code: 'undo_overshoot',
              goal: goal,
              kind: overshoot > 0
                  ? AllocationKind.ALLOCATION_KIND_WITHDRAW
                  : AllocationKind.ALLOCATION_KIND_ALLOCATE,
              amount: overshoot.abs(),
              read: held,
              repairsOnly: true,
            ),
        ],
      );
    }
  }
}
