import '../../../generated/prudent_local/v1/store.pb.dart';
import '../../ledger/envelopes.dart';
import '../../prudent_local_store.dart';
import '../integrity_issue.dart';
import '../integrity_runner.dart';
import '../store_snapshot.dart';
import 'goal_repairs.dart';

/// A goal's envelope below zero (phase-0 §0.3 row 6.24, ADR-102 D6).
///
/// The server refuses an entry that would take an envelope below zero (`GoalAllocationResource`,
/// row 6.24). Entries are append-only with random ids, so two devices that each withdraw what the
/// envelope held, offline, both write — and the merged envelope is negative, which no device did.
/// The history is never edited: the repair is a compensating `ALLOCATE` of the deficit, a new entry
/// on top of the others, which the person chooses — one record however many devices choose it
/// ([GoalRepairs], ADR-120). An envelope that undoing the overshoot of repairs made apart brings to zero
/// or above is `RepairsMadeApartCheck`'s alone (ADR-186).
final class EnvelopeBelowZeroCheck implements IntegrityCheck {
  const EnvelopeBelowZeroCheck();

  @override
  String get name => 'envelope_below_zero';

  @override
  Iterable<IntegrityIssue> check(StoreSnapshot snapshot, PrudentLocalStore store) sync* {
    final envelopes = goalEnvelopes(snapshot.goalAllocations.values);
    for (final goal in snapshot.goals.values) {
      final amount = envelopes[goal.id] ?? 0;
      if (amount >= 0) continue;
      final read = GoalRepairs.entriesOf(snapshot.goalAllocations.values, goal.id);
      final repaired = RepairedEntries.of(read, goal.id);
      if (repaired.leftOnceUndone(amount) >= 0) continue;
      yield IntegrityIssue(
        code: 'goal.envelope_below_zero',
        collection: 'goals',
        recordId: goal.id,
        facts: {'goalId': goal.id, 'currency': goal.currency, 'deficitMinor': '${-amount}'},
        actions: [
          if (repaired.incomplete)
            GoalRepairs.notYet(store, 'allocate_deficit', goal.id)
          else
            GoalRepairs.compensate(
              store,
              code: 'allocate_deficit',
              goal: goal,
              kind: AllocationKind.ALLOCATION_KIND_ALLOCATE,
              amount: -amount,
              read: read,
            ),
        ],
      );
    }
  }
}
