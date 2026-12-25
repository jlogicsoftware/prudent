import 'package:zen_core/zen_core.dart';

import '../../../generated/prudent_local/v1/store.pb.dart';
import '../../ledger/envelopes.dart';
import '../../prudent_local_store.dart';
import '../integrity_issue.dart';
import '../integrity_runner.dart';
import '../store_snapshot.dart';
import 'goal_repairs.dart';

/// A goal one of whose repairs lists an entry this device does not hold, when nothing else lists the
/// goal (ADR-189, jlogicsoftware/prudent#394).
///
/// A sync can deliver a repair before an entry it was computed from. The envelope is then off by that
/// entry, and it may look like any other: at zero or above, in a goal that is not archived, no other
/// check says anything. Nothing can be repaired until the entry arrives, so the one action only looks
/// again. While another goal issue is listed its own action refuses with
/// [IntegrityRefusals.entriesMissing], so this one is not listed beside it.
final class EntriesMissingCheck implements IntegrityCheck {
  const EntriesMissingCheck();

  @override
  String get name => 'entries_missing';

  @override
  Iterable<IntegrityIssue> check(StoreSnapshot snapshot, PrudentLocalStore store) sync* {
    final envelopes = goalEnvelopes(snapshot.goalAllocations.values);
    for (final goal in snapshot.goals.values) {
      final repaired = RepairedEntries.of(snapshot.goalAllocations.values, goal.id);
      if (!repaired.incomplete || repaired.madeApart) continue;
      final amount = envelopes[goal.id] ?? 0;
      // [EnvelopeBelowZeroCheck]'s and [ArchivedGoalMoneyCheck]'s.
      if (amount < 0 || (amount > 0 && goal.status == GoalState.GOAL_STATE_ARCHIVED)) {
        continue;
      }
      yield IntegrityIssue(
        code: 'goal.entries_missing',
        collection: 'goals',
        recordId: goal.id,
        facts: {'goalId': goal.id, 'currency': goal.currency},
        actions: [IntegrityAction.now('check_again', () async => _lookAgain(store, goal.id))],
      );
    }
  }

  /// Writes nothing: succeeds once the entries are here, so the list is read afresh.
  static ZenResult<Object?> _lookAgain(PrudentLocalStore store, String goalId) =>
      switch (store.goalAllocations.list()) {
        ZenFailure(:final error) => ZenResult.err(error),
        ZenSuccess(:final data) =>
          RepairedEntries.of(data, goalId).incomplete
              ? ZenResult.err(IntegrityRefusals.entriesMissingError)
              : const ZenResult.ok(null),
      };
}
