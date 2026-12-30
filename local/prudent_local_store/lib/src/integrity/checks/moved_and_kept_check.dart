import 'package:zen_core/zen_core.dart';

import '../../../generated/prudent_local/v1/store.pb.dart';
import '../../prudent_local_store.dart';
import '../../write_expect.dart';
import '../integrity_issue.dart';
import '../integrity_runner.dart';
import '../store_snapshot.dart';

/// An imported record that is here more than once because its account was changed (ADR-199).
///
/// `Ledger.updateRecord` writes such a record under a new id, which names the old one
/// (`Record.rekeyed_from`), and deletes the old one in the same batch. So the records that name one
/// id, and the record with that id if it is there, all stand for one statement row: its id is
/// derived from that row and its account. Two ways lead to more than one of them:
///
/// - another device edited the original offline, the merge asked about a delete against an edit, and
///   the person kept the edit;
/// - the statement was imported again after the move, which finds no record holding its key (as on
///   the server, ADR-091). Moved again, the original is gone and two moved forms stand, so the group
///   does not depend on the original being there.
///
/// There is no "keep both": the person picks the one to delete, and is asked again while two are
/// left. The delete also counts on every one it keeps (`Record.kept_by_repairs`, as ADR-148 does for
/// corrections), so two devices that each delete the other's choice offline are asked, instead of
/// losing the payment.
///
/// While the original is in conflict nothing is asked, because its answer may already settle this. A
/// moved form in conflict is left out until it is settled.
final class MovedAndKeptCheck implements IntegrityCheck {
  const MovedAndKeptCheck();

  @override
  String get name => 'moved_and_kept';

  @override
  Iterable<IntegrityIssue> check(StoreSnapshot snapshot, PrudentLocalStore store) sync* {
    // The id a record had before its account was changed → the records it became.
    final became = <String, List<Record>>{};
    for (final record in snapshot.records.values) {
      if (record.rekeyedFrom.isEmpty || !_settled(store, record.id)) continue;
      (became[record.rekeyedFrom] ??= []).add(record);
    }
    for (final MapEntry(key: original, value: moved) in became.entries) {
      if (!_settled(store, original)) continue;
      final shown = {
        for (final r in [?snapshot.records[original], ...moved]) r.id: r,
      };
      if (shown.length < 2) continue;
      final ids = shown.keys.toList()..sort();
      yield IntegrityIssue(
        code: 'record.moved_and_kept',
        collection: 'records',
        // The id they all come from; there may be no record under it any more.
        recordId: original,
        key: ids.join('+'),
        facts: {'records': ids.join(',')},
        actions: [
          IntegrityAction.choose(
            'delete_one_record',
            ids,
            (chosen) => _deleteOne(store, shown, chosen),
          ),
        ],
      );
    }
  }

  /// Whether [id] waits in no conflict. One that cannot be read counts as waiting.
  static bool _settled(PrudentLocalStore store, String id) =>
      switch (store.records.conflictFor(id)) {
        ZenSuccess(:final data) => data == null,
        ZenFailure() => false,
      };

  /// Deletes [chosen] and counts on every other of [shown] that a repair kept it, as one write that
  /// is refused unless each of them is exactly as it was shown: the person chose by the account and
  /// the amount they read, and one deleted elsewhere since may have been the last other one.
  static Future<ZenResult<Object?>> _deleteOne(
    PrudentLocalStore store,
    Map<String, Record> shown,
    String chosen,
  ) {
    ZenError gone() => IntegrityRefusals.issueGoneError;
    if (!shown.keys.every((id) => _settled(store, id))) return Future.value(ZenResult.err(gone()));
    final batch = StoreBatch(store);
    for (final MapEntry(key: id, value: record) in shown.entries) {
      final expect = WriteExpects.asRead(record, gone: gone, changed: gone);
      if (id == chosen) {
        batch.deleteRecord(id, expect: expect);
      } else {
        batch.putRecord(
          record.deepCopy()..keptByRepairs = record.keptByRepairs + 1,
          expect: expect,
        );
      }
    }
    return store.writeAll(batch);
  }
}
