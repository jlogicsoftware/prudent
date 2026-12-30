import 'dart:math';

import 'package:protobuf/protobuf.dart';
import 'package:zen_core/zen_core.dart';
import 'package:zen_store/zen_store.dart';

import '../../../generated/prudent_local/v1/store.pb.dart';
import '../../derived_ids.dart';
import '../../move_in/moved_row_list.dart';
import '../../prudent_local_store.dart';
import '../../write_expect.dart';
import '../integrity_issue.dart';
import '../integrity_runner.dart';
import '../store_snapshot.dart';

/// Rows an older export brought that a newer export of the same history no longer has (ADR-198).
///
/// Two devices, both empty and not yet synced, each move in an export; between the two exports a row
/// was deleted on the server. The newer export says nothing about it, so after the devices sync the
/// row stands as if only the older device had it, and a deleted record changes a balance again. The
/// lists each move wrote ([MovedRowList]) show it: in an older list, not in the newest, and still in
/// the store. One issue names all of them, and the person removes them together or keeps them.
///
/// - **Only exports of one server account are compared** ([MovedRowList.owner]), by the server's own
///   time. Prudent Local's data copy has no list, because its time does not say how much of the
///   server's history it knows.
/// - **Only complete lists are compared**, and a list never changes, so a row the newest export has is
///   never named. A list can be here before its rows: until the newer form of a record arrives, its
///   older form reads as a deleted row and not as a copy.
/// - **What goes with a row is named with it**: the currencies of an account and the states of a plan,
///   those added on a device included. Kept or removed, they are answered for together.
/// - **A row in conflict is left to its conflict**, and so is every account, plan and category that
///   any side of it names, with everything on that account or plan: whichever side the person
///   chooses, what it names must still be there.
/// - **A record that two exports have under two ids is here twice**, not deleted: a payment whose plan
///   was deleted, an imported record moved to another account. The older form is a copy while the
///   newer one is here; that is an issue of its own, whose one answer is to remove the copy, because
///   keeping both counts the money twice. Once the newer form is gone the older is an ordinary row.
///   An id means what the newest list that has it says: a statement imported again on the server puts
///   another record under the id the moved one had, and that is no copy.
final class MovedRowsGoneCheck implements IntegrityCheck {
  const MovedRowsGoneCheck();

  /// How many ids the `sample` fact names, for the app to show by name.
  static const int sampleSize = 5;

  @override
  String get name => 'moved_rows_gone';

  @override
  Iterable<IntegrityIssue> check(StoreSnapshot snapshot, PrudentLocalStore store) sync* {
    for (final gone in _find(snapshot, store)) {
      final facts = {
        'count': '${gone.rows.length}',
        for (final kind in _Kind.values)
          if (gone.rows.where((r) => r.kind == kind).length case final n when n > 0)
            kind.collection: '$n',
        'sample': gone.rows.take(sampleSize).map((r) => r.id).join(','),
        // The app shows both amounts where they differ: removing the older form loses its own.
        if (gone.copies) ...{
          'twins': gone.rows.take(sampleSize).map((r) => r.twin!.id).join(','),
          if (gone.rows.where((r) => r.amountDiffers).length case final n when n > 0)
            'amounts_differ': '$n',
        },
      };
      final remove = IntegrityAction.now(
        gone.copies ? 'remove_moved_copies' : 'remove_moved_rows',
        () => _remove(store, gone),
      );
      yield gone.copies
          ? IntegrityIssue(
              code: 'move_in.rows_twice',
              collection: 'moved_rows',
              recordId: gone.newest.move,
              facts: facts,
              actions: [remove],
            )
          : IntegrityIssue(
              code: 'move_in.rows_gone',
              collection: 'moved_rows',
              recordId: gone.newest.move,
              facts: facts,
              actions: [remove, IntegrityAction.now('keep_moved_rows', () => _keep(store, gone))],
            );
    }
  }

  static List<_Gone> _find(StoreSnapshot snapshot, PrudentLocalStore store) {
    // Almost every store holds one list at most.
    if (snapshot.movedRows.length < 2) return const [];
    final byOwner = <String, List<MovedRowList>>{};
    for (final list in MovedRowList.read(snapshot.movedRows.values)) {
      (byOwner[list.owner] ??= []).add(list);
    }
    final conflicts = <_Kind, Map<String, List<GeneratedMessage>>>{};
    Map<String, List<GeneratedMessage>> disputed(_Kind kind) =>
        conflicts[kind] ??= _disputed(kind.of(store));
    // Several, when a record was moved, imported again and moved again.
    final rekeyed = <String, List<Record>>{};
    for (final record in snapshot.records.values) {
      if (record.rekeyedFrom.isNotEmpty) (rekeyed[record.rekeyedFrom] ??= []).add(record);
    }
    final out = <_Gone>[];
    for (final lists in byOwner.values) {
      final latest = lists.map((l) => l.exportedAtMs).reduce((a, b) => a > b ? a : b);
      final older = lists.where((l) => l.exportedAtMs != latest).toList();
      if (older.isEmpty) continue;
      final newest = lists.where((l) => l.exportedAtMs == latest).toList()
        ..sort((a, b) => a.move.compareTo(b.move));
      final (:copies, forms: twofold) = _copies(lists, snapshot, rekeyed, disputed);
      var gone = <_Row>[];
      for (final kind in _Kind.values) {
        final live = kind.live(snapshot);
        final listed = {for (final list in older) ...?list.rows[kind.collection]};
        for (final id in listed.toList()..sort()) {
          if (newest.any((l) => l.rows[kind.collection]?.contains(id) ?? false)) continue;
          if (kind == _Kind.records && twofold.contains(id)) continue;
          for (final row in [?live[id], if (kind == _Kind.records) ...?rekeyed[id]]) {
            // A state that skips nothing holds at most a read mark, which is not worth a question.
            if (row is OccurrenceState && !row.skipped) continue;
            if (PrudentLocalStore.keptAsOf(row) >= latest) continue;
            gone.add(_Row(kind, row.getField(1) as String, row));
          }
        }
      }
      final named = {for (final row in gone) row.id};
      gone.addAll([
        for (final c in snapshot.accountCurrencies.values)
          if (named.contains(c.accountId) && !named.contains(c.id))
            _Row(_Kind.accountCurrencies, c.id, c),
        for (final o in snapshot.occurrences.values)
          if (named.contains(o.planId) && !named.contains(o.id)) _Row(_Kind.occurrences, o.id, o),
      ]);
      gone = _withoutDisputed(gone, disputed, store);
      // Copies first: one of them can be all that still uses an account the other issue names.
      if (copies.isNotEmpty) out.add(_Gone(newest.first, copies, copies: true));
      if (gone.isNotEmpty) out.add(_Gone(newest.first, gone, copies: false));
    }
    return out;
  }

  /// The records that stand beside a newer form of themselves, each with that form ([_Row.twin]), and
  /// the listed ids of every record that has two forms here or one in conflict, which are not
  /// "gone" whatever the newest list says.
  static ({List<_Row> copies, Set<String> forms}) _copies(
    List<MovedRowList> lists,
    StoreSnapshot snapshot,
    Map<String, List<Record>> rekeyed,
    Map<String, List<GeneratedMessage>> Function(_Kind kind) disputed,
  ) {
    // Id in the export → each id it was moved in under → the time of the newest list that has it. Only
    // a record some list gave an id of its own can have two.
    final forms = <String, Map<String, int>>{};
    // Whose id a derived one is now: the source the newest list that has it gives.
    final owners = <String, ({int at, String source})>{};
    for (final list in lists) {
      for (final MapEntry(key: id, value: source) in list.recordSources.entries) {
        forms[source] ??= {};
        final known = owners[id];
        if (known == null || known.at < list.exportedAtMs) {
          owners[id] = (at: list.exportedAtMs, source: source);
        }
      }
    }
    if (forms.isEmpty) return (copies: const [], forms: const {});
    for (final list in lists) {
      for (final id in list.rows['records'] ?? const <String>{}) {
        final source = list.sourceOf(id);
        if ((owners[id]?.source ?? source) != source) continue;
        final times = forms[source];
        if (times != null) times[id] = max(times[id] ?? 0, list.exportedAtMs);
      }
    }
    final copies = <_Row>[];
    final twofold = <String>{};
    for (final times in forms.values) {
      if (times.length < 2) continue;
      final live = [
        for (final MapEntry(key: id, value: at) in times.entries)
          for (final record in [?snapshot.records[id], ...?rekeyed[id]]) (at: at, record: record),
      ]..sort((a, b) => b.at.compareTo(a.at));
      final calm =
          !times.keys.any(disputed(_Kind.records).containsKey) &&
          !live.any((form) => disputed(_Kind.records).containsKey(form.record.id));
      final older = live.where((form) => form.at < live.first.at);
      if (calm && older.isEmpty) continue;
      twofold.addAll(times.keys);
      if (!calm) continue;
      for (final form in older) {
        copies.add(_Row(_Kind.records, form.record.id, form.record, twin: live.first.record));
      }
    }
    // Those whose amount would be lost first: the issue names only the first few.
    copies.sort(
      (a, b) =>
          a.amountDiffers == b.amountDiffers ? a.id.compareTo(b.id) : (a.amountDiffers ? -1 : 1),
    );
    return (copies: copies, forms: twofold);
  }

  /// [gone] without what is in conflict and without the accounts, plans and categories any side of a
  /// conflict is on, belongs to or is filed under (the default account of the settings too), with
  /// everything on those accounts and plans.
  static List<_Row> _withoutDisputed(
    List<_Row> gone,
    Map<String, List<GeneratedMessage>> Function(_Kind kind) disputed,
    PrudentLocalStore store,
  ) {
    if (gone.isEmpty) return gone;
    final held = <String>{
      for (final kind in _Kind.values)
        for (final MapEntry(key: id, value: sides) in disputed(kind).entries) ...[
          id,
          for (final side in sides) ...[..._parents(side), ?_categoryOf(side)],
        ],
      for (final side in _disputed(store.settings).values.expand((sides) => sides))
        (side as Settings).defaultAccountId,
    };
    return _spread(gone, held, (_) => const {});
  }

  /// The rows of [rows] that neither are in [held] nor hang on something of [rows] that is: an
  /// account that stays keeps its currencies, records, transfers and plans, or its balance would be
  /// one nobody ever had. A row that stays holds what [more] says of it, until nothing changes.
  static List<_Row> _spread(
    List<_Row> rows,
    Set<String> held,
    Set<String> Function(List<_Row> leaving) more,
  ) {
    var leaving = rows;
    final named = {for (final row in rows) row.id};
    final staying = held.intersection(named);
    while (true) {
      final next = <_Row>[];
      for (final row in leaving) {
        final parents = _parents(row.value);
        if (staying.contains(row.id) || parents.any(staying.contains)) {
          staying
            ..add(row.id)
            ..addAll(parents.where(named.contains));
        } else {
          next.add(row);
        }
      }
      staying.addAll(more(next).where(named.contains));
      final settled = next.length == leaving.length;
      if (settled && !next.any((row) => staying.contains(row.id))) return next;
      leaving = next;
    }
  }

  /// What [row] is a part of: the accounts and account currencies its money is on, or its plan.
  static Iterable<String> _parents(GeneratedMessage row) => switch (row) {
    AccountCurrency(:final accountId) => [accountId],
    OccurrenceState(:final planId) => [planId],
    _ => [
      for (final p in _postings(row)) ...[
        p.accountId,
        DerivedIds.accountCurrency(p.accountId, p.currency),
      ],
    ],
  };

  static List<Posting> _postings(GeneratedMessage row) => switch (row) {
    Record(:final posting) || Plan(:final posting) => [posting],
    Transfer(:final source, :final destination) => [source, destination],
    _ => const [],
  };

  /// The category [row] is filed under.
  static String? _categoryOf(GeneratedMessage row) => switch (row) {
    Record() => row.hasCategoryId() ? row.categoryId : null,
    Plan(:final categoryId) ||
    Budget(:final categoryId) ||
    BudgetCarryOverReset(:final categoryId) => categoryId,
    _ => null,
  };

  /// Each record of [collection] in conflict, with every value a side of it holds. What the store
  /// shows is one of them, so reading only that would miss what the person may yet choose.
  static Map<String, List<GeneratedMessage>> _disputed(
    ZenCollection<GeneratedMessage> collection,
  ) => switch (collection.conflicts()) {
    ZenSuccess(:final data) => {
      for (final conflict in data) conflict.id: [for (final side in conflict.sides) ?side.value],
    },
    // The snapshot has just read this collection, so this is not reached; nothing is offered
    // about a collection that cannot be read.
    ZenFailure(:final error) => throw StateError('conflicts of ${collection.name}: $error'),
  };

  /// Deletes the rows of [gone] as one write, and the default-account setting that names one. An
  /// account, a currency or a category that something not in [gone] still uses stays, as the ledger
  /// refuses to delete one, with everything on it ([_spread]), and stays in the issue; refused when
  /// nothing else is left to remove.
  static Future<ZenResult<Object?>> _remove(PrudentLocalStore store, _Gone gone) {
    return switch (StoreSnapshot.read(store)) {
      ZenSuccess(:final data) => _removeFrom(data, store, gone),
      ZenFailure(:final error) => Future.value(ZenResult.err(error)),
    };
  }

  /// [_remove] once the store is read. Apart from it because Dart 3.14's release compiler crashes on
  /// the two as one method ("linearscan.cc: unreachable code"); tests and debug builds do not show it.
  static Future<ZenResult<Object?>> _removeFrom(
    StoreSnapshot snapshot,
    PrudentLocalStore store,
    _Gone gone,
  ) {
    final rows = _spread(gone.rows, const {}, (leaving) => _used(snapshot, store, leaving));
    if (rows.isEmpty) return Future.value(ZenResult.err(IntegrityRefusals.stillUsedError));
    final batch = StoreBatch(store);
    _each(rows, gone, store, (row, expect) => row.kind.delete(batch, row.id, expect), (now) {
      return _used(now, store, rows).isEmpty ? null : _issueGone();
    });
    // The form that stays is edited in the same write, so that deleting it on another device that has
    // not seen this is a conflict and not the loss of both (the pattern of ADR-148).
    final twins = {for (final row in rows) ?row.twin?.id: row.twin!};
    for (final twin in twins.values) {
      batch.putRecord(
        twin.deepCopy()..keptByRepairs = twin.keptByRepairs + 1,
        expect: WriteExpects.asRead(twin, gone: _issueGone, changed: _issueGone),
      );
    }
    final settings = snapshot.settings;
    if (settings != null &&
        settings.hasDefaultAccountId() &&
        rows.any((r) => r.kind == _Kind.accounts && r.id == settings.defaultAccountId)) {
      batch.putSettings(
        settings.deepCopy()..clearDefaultAccountId(),
        expect: WriteExpects.asRead(settings, gone: _issueGone, changed: _issueGone),
      );
    }
    return store.writeAll(batch);
  }

  /// Marks every row of [gone] kept against the newest export, as one write. It edits the rows
  /// themselves on purpose: see `MovedRows` in store.proto.
  static Future<ZenResult<Object?>> _keep(PrudentLocalStore store, _Gone gone) {
    final batch = StoreBatch(store);
    _each(
      gone.rows,
      gone,
      store,
      (row, expect) {
        row.kind.put(batch, PrudentLocalStore.kept(row.value, gone.newest.exportedAtMs), expect);
      },
      (now) {
        // A row added to an account since the issue was shown would be left unmarked, and a removal
        // elsewhere would take it without a word.
        final named = _named(now, store, gone);
        return named.length == gone.rows.length ? null : _issueGone();
      },
    );
    return store.writeAll(batch);
  }

  /// Stages [write] for each of [rows], each only while its row is exactly as it was read. The first
  /// also finds, inside the store's turn, that every row shown is still one the check would name (a
  /// still newer export that has it may have arrived) and that [refuses] has nothing to say.
  static void _each(
    List<_Row> rows,
    _Gone gone,
    PrudentLocalStore store,
    void Function(_Row row, WriteExpect<GeneratedMessage> expect) write,
    ZenError? Function(StoreSnapshot now) refuses,
  ) {
    for (final (i, row) in rows.indexed) {
      final asRead = WriteExpects.asRead<GeneratedMessage>(
        row.value,
        gone: _issueGone,
        changed: _issueGone,
      );
      write(
        row,
        i > 0
            ? asRead
            : (current) =>
                  asRead(current) ??
                  switch (StoreSnapshot.read(store)) {
                    ZenSuccess(data: final now) =>
                      _stillGone(now, store, gone) ? refuses(now) : _issueGone(),
                    ZenFailure(:final error) => error,
                  },
      );
    }
  }

  static bool _stillGone(StoreSnapshot now, PrudentLocalStore store, _Gone gone) {
    final named = _named(now, store, gone);
    return gone.rows.every((row) => named.contains(row.id));
  }

  /// The ids the check names now in the issue [gone] was shown as.
  static Set<String> _named(StoreSnapshot now, PrudentLocalStore store, _Gone gone) => {
    for (final g in _find(now, store))
      if (g.newest.move == gone.newest.move && g.copies == gone.copies)
        for (final row in g.rows) row.id,
  };

  /// The accounts, account currencies and categories of [rows] that something outside [rows] uses,
  /// on any side of a conflict, as the ledger's own deletes read it (`LedgerView.recordValues`). An
  /// account in use keeps all its currencies.
  static Set<String> _used(StoreSnapshot now, PrudentLocalStore store, List<_Row> rows) {
    final leaving = {for (final row in rows) row.id};
    final accounts = <String>{};
    final used = <String>{};
    for (final (shown, collection)
        in <(Map<String, GeneratedMessage>, ZenCollection<GeneratedMessage>)>[
          (now.records, store.records),
          (now.transfers, store.transfers),
          (now.plans, store.plans),
          (now.accountCurrencies, store.accountCurrencies),
          (now.budgets, store.budgets),
          (now.budgetResets, store.budgetResets),
        ]) {
      for (final row in [
        ...shown.values,
        for (final sides in _disputed(collection).values) ...sides,
      ]) {
        if (leaving.contains(row.getField(1))) continue;
        for (final p in _postings(row)) {
          accounts.add(p.accountId);
          used.add(DerivedIds.accountCurrency(p.accountId, p.currency));
        }
        if (row is AccountCurrency) accounts.add(row.accountId);
        if (_categoryOf(row) case final category?) used.add(category);
      }
    }
    return {
      for (final row in rows)
        if (switch (row.value) {
          Account(:final id) => accounts.contains(id),
          AccountCurrency(:final id, :final accountId) =>
            used.contains(id) || (leaving.contains(accountId) && accounts.contains(accountId)),
          Category(:final id) => used.contains(id),
          _ => false,
        })
          row.id,
    };
  }

  static ZenError _issueGone() => IntegrityRefusals.issueGoneError;
}

/// The rows of one issue, and the list that no longer has them.
final class _Gone {
  const _Gone(this.newest, this.rows, {required this.copies});
  final MovedRowList newest;
  final List<_Row> rows;

  /// Whether these are second copies of records that are here under a newer id.
  final bool copies;
}

/// One row as it was read.
final class _Row {
  const _Row(this.kind, this.id, this.value, {this.twin});
  final _Kind kind;
  final String id;
  final GeneratedMessage value;

  /// The newer form of this record, when this is a copy.
  final Record? twin;

  /// Whether the newer form has another amount or currency than this copy.
  bool get amountDiffers {
    final (older, newer) = ((value as Record).posting, twin!.posting);
    return older.amountMinor != newer.amountMinor || older.currency != newer.currency;
  }
}

/// The collections a server row can disappear from, in the order the issue names them. Goals,
/// carry-over resets and envelope entries are never deleted there.
enum _Kind {
  accounts('accounts'),
  records('records'),
  transfers('transfers'),
  plans('plans'),
  budgets('budgets'),
  categories('categories'),
  accountCurrencies('account_currencies'),
  occurrences('occurrences');

  const _Kind(this.collection);

  final String collection;

  Map<String, GeneratedMessage> live(StoreSnapshot s) => switch (this) {
    accounts => s.accounts,
    records => s.records,
    transfers => s.transfers,
    plans => s.plans,
    budgets => s.budgets,
    categories => s.categories,
    accountCurrencies => s.accountCurrencies,
    occurrences => s.occurrences,
  };

  ZenCollection<GeneratedMessage> of(PrudentLocalStore s) => switch (this) {
    accounts => s.accounts,
    records => s.records,
    transfers => s.transfers,
    plans => s.plans,
    budgets => s.budgets,
    categories => s.categories,
    accountCurrencies => s.accountCurrencies,
    occurrences => s.occurrences,
  };

  void delete(StoreBatch b, String id, WriteExpect<GeneratedMessage> expect) => switch (this) {
    accounts => b.deleteAccount(id, expect: expect),
    records => b.deleteRecord(id, expect: expect),
    transfers => b.deleteTransfer(id, expect: expect),
    plans => b.deletePlan(id, expect: expect),
    budgets => b.deleteBudget(id, expect: expect),
    categories => b.deleteCategory(id, expect: expect),
    accountCurrencies => b.deleteAccountCurrency(id, expect: expect),
    occurrences => b.deleteOccurrenceState(id, expect: expect),
  };

  void put(StoreBatch b, GeneratedMessage row, WriteExpect<GeneratedMessage> expect) =>
      switch (this) {
        accounts => b.putAccount(row as Account, expect: expect),
        records => b.putRecord(row as Record, expect: expect),
        transfers => b.addTransfer(row as Transfer, expect: expect),
        plans => b.putPlan(row as Plan, expect: expect),
        budgets => b.putBudget(row as Budget, expect: expect),
        categories => b.putCategory(row as Category, expect: expect),
        accountCurrencies => b.putAccountCurrency(row as AccountCurrency, expect: expect),
        occurrences => b.putOccurrenceState(row as OccurrenceState, expect: expect),
      };
}
