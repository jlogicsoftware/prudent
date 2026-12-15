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
/// Each repair lists what it compensated (`GoalAllocation.compensates`). Two repairs of one goal and
/// one kind neither of which lists the other were made without seeing each other. Every repair brings
/// the entries it lists to zero, so the repairs and everything they list should sum to zero; the
/// difference is the overshoot, undone by **one** compensating entry — never a delete, the history is
/// append-only. A repair that saw part of the group counts in that sum too: an undo made before a third
/// repair arrived has already taken some of the overshoot out. Any later repair that lists the whole
/// group (a deficit repaired again from the merged entries) settles it.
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
    final byGoal = <String, List<GoalAllocation>>{};
    for (final entry in snapshot.goalAllocations.values) {
      if (entry.compensates.isEmpty) continue;
      final goalId = entry.hasTargetGoalId() ? entry.targetGoalId : entry.sourceGoalId;
      byGoal.putIfAbsent(goalId, () => []).add(entry);
    }
    for (final MapEntry(key: goalId, value: repairs) in byGoal.entries) {
      // Repairs apart and the undos of them can each be a group over the same entries: listed once.
      final listed = <String>{};
      final goal = snapshot.goals[goalId];
      if (goal == null) continue;
      for (final kind in AllocationKind.values) {
        final ofKind = repairs.where((r) => r.kind == kind).toList();
        final apart = {
          for (final a in ofKind)
            for (final b in ofKind)
              if (a.id != b.id && !a.compensates.contains(b.id) && !b.compensates.contains(a.id)) a,
        };
        if (apart.length < 2) continue;
        final apartIds = {for (final r in apart) r.id};
        // A repair made afterwards that saw every one of them — an `undo_overshoot`, or a deficit
        // repaired again — was computed from their sum, and settled them.
        if (repairs.any((r) => apartIds.every(r.compensates.contains))) continue;
        // The group, the repairs that saw part of it, and everything these list.
        final involved = {
          for (final r in repairs)
            if (apartIds.contains(r.id) || r.compensates.any(apartIds.contains)) ...[
              r.id,
              ...r.compensates,
            ],
        };
        final read = [for (final id in involved) ?snapshot.goalAllocations[id]];
        // Brought to zero once, they would sum to zero.
        final overshoot = read.fold(0, (sum, e) => sum + GoalRepairs.signedFor(e, goalId));
        if (overshoot == 0) continue;
        if (!listed.add((involved.toList()..sort()).join('+'))) continue;
        final ids = apartIds.toList()..sort();
        yield IntegrityIssue(
          code: 'goal.repairs_made_apart',
          collection: 'goal_allocations',
          recordId: ids.first,
          key: ids.join('+'),
          facts: {
            'goalId': goalId,
            'currency': goal.currency,
            'overshootMinor': '${overshoot.abs()}',
          },
          actions: [
            GoalRepairs.compensate(
              store,
              code: 'undo_overshoot',
              goal: goal,
              kind: overshoot > 0
                  ? AllocationKind.ALLOCATION_KIND_WITHDRAW
                  : AllocationKind.ALLOCATION_KIND_ALLOCATE,
              amount: overshoot.abs(),
              read: read,
              repairsShown: GoalRepairs.repairEntriesOf(snapshot.goalAllocations.values, goalId),
            ),
          ],
        );
      }
    }
  }
}
