import 'package:zen_core/zen_core.dart';

import '../../../generated/prudent_local/v1/store.pb.dart';
import '../../derived_ids.dart';
import '../../write_expect.dart';
import '../../prudent_local_store.dart';
import '../integrity_issue.dart';
import '../integrity_runner.dart';
import '../store_snapshot.dart';
import 'repairs.dart';

/// An occurrence that one device skipped and another confirmed.
///
/// The server cannot reach this state: an occurrence is planned, skipped or completed, and only a
/// planned one can be confirmed (`OccurrenceState.successors`, row 6.37). Here "skipped" is a stored
/// state and "completed" is the confirming record, written on two devices that did not see each
/// other, so both can be true. Money moved, so the occurrence reads as completed (`PlanLedger`); the
/// skip is a decision about money that did move, and the person is asked to take it back — clear the
/// skip — or to delete the record, which reopens the occurrence as skipped.
final class OccurrenceSkippedAndPaidCheck implements IntegrityCheck {
  const OccurrenceSkippedAndPaidCheck();

  @override
  String get name => 'occurrence_skipped_and_paid';

  @override
  Iterable<IntegrityIssue> check(StoreSnapshot snapshot, PrudentLocalStore store) sync* {
    for (final state in snapshot.occurrences.values) {
      if (!state.skipped) continue;
      final confirming = DerivedIds.confirmation(state.id);
      if (!snapshot.records.containsKey(confirming)) continue;
      yield IntegrityIssue(
        code: 'occurrence.skipped_and_paid',
        collection: 'occurrences',
        recordId: state.id,
        facts: {'planId': state.planId, 'date': state.occurrenceDate, 'recordId': confirming},
        actions: [
          IntegrityAction.now('clear_skip', () => _clearSkip(store, state.id, confirming)),
          IntegrityAction.now(
            'delete_record',
            // Deleting the payment reopens the occurrence as skipped, so it is right only while the
            // skip is still there to be kept: after the other device took it back, this would
            // delete money that moved for nothing (ADR-149).
            () => store.deleteRecord(
              confirming,
              // Nor while the skip itself is disputed: it may yet be settled as taken back.
              expect: (current) => switch (store.occurrences.conflictFor(state.id)) {
                ZenSuccess(data: null) => Repairs.whileBroken<Record>(
                  (_) => _skipped(store, state.id),
                )(current),
                ZenSuccess() => _unsettled,
                ZenFailure(:final error) => error,
              },
            ),
          ),
        ],
      );
    }
  }

  /// Whether the occurrence [stateId] is still skipped, as the store holds it now.
  static bool _skipped(PrudentLocalStore store, String stateId) =>
      store.occurrences.get(stateId).dataOrNull?.skipped ?? false;

  static const _unsettled = ZenConflictError(
    'This payment is not settled; settle its conflicts first.',
    internalData: {'code': IntegrityRefusals.paymentUnsettled},
  );

  /// Takes the skip back on the state as it stands when the person acts, and only while the state is
  /// still skipped and the confirming record is still there: with the payment deleted elsewhere, the
  /// skip is the whole truth and is not the person's to take back from here (ADR-149).
  ///
  /// It also marks the payment it keeps (`Record.kept_by_repairs`, ADR-157), in the same write. A
  /// device that deletes the payment without having seen the mark meets a delete-against-edit
  /// conflict, so a skip taken back here and a payment deleted on another device before either
  /// heard of the other are asked about, instead of leaving a planned occurrence with no money and
  /// no issue.
  static Future<ZenResult<Object?>> _clearSkip(
    PrudentLocalStore store,
    String stateId,
    String confirming,
  ) async {
    // A payment or a state that two devices changed differently is not settled: the write below
    // would be refused by the store with its own words, which no screen may show (ADR-147, ADR-166),
    // so it is refused here by a code the screen words. Nothing is written.
    switch (store.records.conflictFor(confirming)) {
      case ZenSuccess(data: null):
        break;
      case ZenSuccess():
        return ZenResult.err(_unsettled);
      case ZenFailure(:final error):
        return ZenResult.err(error);
    }
    switch (store.occurrences.conflictFor(stateId)) {
      case ZenSuccess(data: null):
        break;
      case ZenSuccess():
        return ZenResult.err(_unsettled);
      case ZenFailure(:final error):
        return ZenResult.err(error);
    }
    final Record payment;
    switch (store.records.get(confirming)) {
      case ZenSuccess(:final data):
        payment = data;
      case ZenFailure(error: ZenNotFoundError()):
        return ZenResult.err(Repairs.issueGone);
      case ZenFailure(:final error):
        return ZenResult.err(error);
    }
    switch (store.occurrences.get(stateId)) {
      case ZenSuccess(:final data):
        final batch = StoreBatch(store)
          ..putOccurrenceState(
            data.deepCopy()..clearSkipped(),
            expect: Repairs.both(
              Repairs.whileBroken<OccurrenceState>(
                (current) => current.skipped && store.records.get(confirming).isSuccess,
              ),
              WriteExpects.asRead(data),
            ),
          )
          ..putRecord(
            payment.deepCopy()..keptByRepairs = payment.keptByRepairs + 1,
            expect: WriteExpects.asRead(payment),
          );
        return store.writeAll(batch);
      case ZenFailure(error: ZenNotFoundError()):
        return ZenResult.err(Repairs.issueGone);
      case ZenFailure(:final error):
        return ZenResult.err(error);
    }
  }
}
