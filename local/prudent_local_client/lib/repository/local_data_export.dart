import 'package:fixnum/fixnum.dart';
import 'package:prudent_local_store/prudent_local_store.dart'
    show Ledger, LedgerGoals, PlanLedger, StoreSnapshot, WireMapper;
import 'package:prudent_proto/generated/prudent/v1/privacy.pb.dart';
import 'package:zen_core/zen_core.dart';

/// The person's data copy: the local counterpart of ADR-071's export (plan unit 9, ADR-100 T14).
///
/// It is the server's document (`DataExport`, format version 1), built from this device's store, so
/// a copy saved here reads like one the server made, and unit 10b's `MoveIn` reads it back: the ids are
/// Local's own, which it accepts beside the server's (ADR-164). What it holds, and why some parts are
/// empty:
///
/// - **settings, accounts, categories, records** come from the [Ledger], exactly as the screens read
///   them: a transfer as its two legs, as the server lists it; balances derived, settled values only
///   (ADR-113). A record two devices disagree about is in it as the store shows it, because the copy
///   is of what the person has, not of a figure.
/// - **record import keys** (ADR-110): each imported record's statement key beside it.
/// - **plans, budgets, carry-over resets and goals** are mapped from the store as they are held
///   (units 6a and 6b); **goal allocations** come from the [Ledger], in the history's order.
/// - **occurrences** are the dates Local stores something about, from [PlanLedger.storedOccurrences]
///   (ADR-164): each skipped or read one and each one a record confirmed, as the `PlanOccurrence`
///   rows the server's export lists, with the plan's fields and the status as of the device clock. An
///   occurrence nobody has decided anything about is not listed: it is worked out from its plan's
///   schedule and never stored (ADR-119). The moment a reminder was read has no field on
///   `PlanOccurrence`, so it is `occurrence_reads` beside the rows.
/// - **profile, import sessions and import rows** stay empty: there is no sign-in, and import
///   sessions are device-only and never leave the device (ADR-100 T12, ADR-114).
///
/// The copy is plaintext. The screen that saves it warns first and never uses the clipboard
/// (ADR-100 T14).
final class LocalDataExport {
  /// The format version the server writes (`PrudentDataExporter.FORMAT_VERSION`).
  static const int formatVersion = 1;

  /// The clock; tests replace it.
  final DateTime Function() now;

  const LocalDataExport({this.now = DateTime.now});

  /// The document, or the store's error when something cannot be read — never a partial copy that
  /// reads as complete.
  Future<ZenResult<DataExport>> build(Ledger ledger, PlanLedger plans) async {
    final out = DataExport(
      formatVersion: formatVersion,
      exportedAtMs: Int64(now().toUtc().millisecondsSinceEpoch),
    );
    switch (await ledger.getSettings()) {
      case ZenSuccess(:final data):
        out.settings = data;
      case ZenFailure(:final error):
        return ZenResult.err(error);
    }
    switch (await ledger.listAccounts()) {
      case ZenSuccess(:final data):
        out.accounts.addAll(data.value.accounts);
      case ZenFailure(:final error):
        return ZenResult.err(error);
    }
    switch (await ledger.listCategories()) {
      case ZenSuccess(:final data):
        out.categories.addAll(data.categories);
      case ZenFailure(:final error):
        return ZenResult.err(error);
    }
    switch (await ledger.listRecords()) {
      case ZenSuccess(:final data):
        out.records.addAll(data.records);
      case ZenFailure(:final error):
        return ZenResult.err(error);
    }
    final StoreSnapshot snapshot;
    switch (StoreSnapshot.read(ledger.store)) {
      case ZenSuccess(:final data):
        snapshot = data;
      case ZenFailure(:final error):
        return ZenResult.err(error);
    }
    final records = snapshot.records.values.toList()
      ..sort((a, b) => a.id.compareTo(b.id));
    for (final record in records) {
      if (!record.hasImportKey()) continue;
      out.recordImportKeys.add(
        ExportImportKey(
          recordId: record.id,
          fingerprint: record.importKey.fingerprint,
          occurrence: record.importKey.occurrence,
        ),
      );
    }
    out.plans.addAll(_sorted(snapshot.plans).map(WireMapper.planToWire));
    out.budgets.addAll(_sorted(snapshot.budgets).map(WireMapper.budgetToWire));
    out.carryOverResets.addAll(
      _sorted(snapshot.budgetResets).map(WireMapper.resetToWire),
    );
    out.goals.addAll(_sorted(snapshot.goals).map(WireMapper.goalToWire));
    // Newest recorded first, as the screens and the server's export list them (ADR-139, ADR-141).
    // The numbers behind that order are not on the wire, so the list is all that says it.
    switch (await ledger.listGoalAllocations()) {
      case ZenSuccess(:final data):
        out.goalAllocations.addAll(data.allocations);
      case ZenFailure(:final error):
        return ZenResult.err(error);
    }
    switch (await plans.storedOccurrences(asOf: now())) {
      case ZenSuccess(:final data):
        out.occurrences.addAll(data.occurrences);
        out.occurrenceReads.addAll(data.reads);
      case ZenFailure(:final error):
        return ZenResult.err(error);
    }
    return ZenResult.ok(out);
  }

  static List<T> _sorted<T>(Map<String, T> byId) => [
    for (final id in byId.keys.toList()..sort()) byId[id] as T,
  ];
}
