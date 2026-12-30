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
/// - **Only complete lists are compared**, and a list never changes, so a sync that is half done can
///   show too few rows, never a row wrongly.
/// - **What goes with a row is named with it**: the currencies of an account and the states of a plan,
///   those added on a device included. Kept or removed, they are answered for together.
/// - **A row in conflict is left to its conflict**, and so are its account and everything on that
///   account: kept without the disputed row, they could lose it to a removal elsewhere.
/// - **A record that two exports have under two ids is here twice**, not deleted: a payment whose plan
///   was deleted, an imported record moved to another account. The older form is a copy while the
///   newer one is here; that is an issue of its own, whose one answer is to remove the copy, because
///   keeping both counts the money twice. Once the newer form is gone the older is an ordinary row.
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
    final disputed = <_Kind, Set<String>>{};
    bool settled(_Kind kind, String id) =>
        !(disputed[kind] ??= _disputed(kind.of(store))).contains(id);
    final rekeyed = {
      for (final record in snapshot.records.values)
        if (record.rekeyedFrom.isNotEmpty) record.rekeyedFrom: record,
    };
    final out = <_Gone>[];
    for (final lists in byOwner.values) {
      final latest = lists.map((l) => l.exportedAtMs).reduce((a, b) => a > b ? a : b);
      final older = lists.where((l) => l.exportedAtMs != latest).toList();
      if (older.isEmpty) continue;
      final newest = lists.where((l) => l.exportedAtMs == latest).toList()
        ..sort((a, b) => a.move.compareTo(b.move));
      final (:copies, forms: twofold) = _copies(lists, snapshot, rekeyed, settled);
      var gone = <_Row>[];
      for (final kind in _Kind.values) {
        final live = kind.live(snapshot);
        final listed = {for (final list in older) ...?list.rows[kind.collection]};
        for (final id in listed.toList()..sort()) {
          if (newest.any((l) => l.rows[kind.collection]?.contains(id) ?? false)) continue;
          if (kind == _Kind.records && twofold.contains(id)) continue;
          final row = live[id] ?? (kind == _Kind.records ? rekeyed[id] : null);
          if (row == null) continue;
          // A state that skips nothing holds at most a read mark, which is not worth a question.
          if (row is OccurrenceState && !row.skipped) continue;
          if (PrudentLocalStore.keptAsOf(row) >= latest) continue;
          gone.add(_Row(kind, row.getField(1) as String, row));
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
      gone = _withoutDisputed(gone, snapshot, settled);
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
    Map<String, Record> rekeyed,
    bool Function(_Kind kind, String id) settled,
  ) {
    // Id in the export → each id it was moved in under → the time of the newest list that has it. Only
    // a record some list gave an id of its own can have two.
    final forms = <String, Map<String, int>>{};
    for (final list in lists) {
      for (final source in list.recordSources.values) {
        forms[source] ??= {};
      }
    }
    if (forms.isEmpty) return (copies: const [], forms: const {});
    for (final list in lists) {
      for (final id in list.rows['records'] ?? const <String>{}) {
        final times = forms[list.sourceOf(id)];
        if (times != null) times[id] = max(times[id] ?? 0, list.exportedAtMs);
      }
    }
    final copies = <_Row>[];
    final twofold = <String>{};
    for (final times in forms.values) {
      if (times.length < 2) continue;
      final live = [
        for (final MapEntry(key: id, value: at) in times.entries)
          if (snapshot.records[id] ?? rekeyed[id] case final record?) (at: at, record: record),
      ]..sort((a, b) => b.at.compareTo(a.at));
      final calm =
          times.keys.every((id) => settled(_Kind.records, id)) &&
          live.every((form) => settled(_Kind.records, form.record.id));
      if (calm && live.length < 2) continue;
      twofold.addAll(times.keys);
      if (!calm) continue;
      for (final form in live.skip(1)) {
        if (form.at == live.first.at) continue;
        copies.add(_Row(_Kind.records, form.record.id, form.record, twin: live.first.record));
      }
    }
    copies.sort((a, b) => a.id.compareTo(b.id));
    return (copies: copies, forms: twofold);
  }

  /// [gone] without what is in conflict and without the accounts and plans a row in conflict belongs
  /// to, with everything on them.
  static List<_Row> _withoutDisputed(
    List<_Row> gone,
    StoreSnapshot snapshot,
    bool Function(_Kind kind, String id) settled,
  ) {
    final held = <String>{
      for (final row in gone)
        if (!settled(row.kind, row.id)) row.id,
      for (final kind in const [
        _Kind.records,
        _Kind.transfers,
        _Kind.plans,
        _Kind.accountCurrencies,
        _Kind.occurrences,
      ])
        for (final MapEntry(key: id, value: row) in kind.live(snapshot).entries)
          if (!settled(kind, id)) ..._parents(row),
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
    Record(:final posting) || Plan(:final posting) => _posted([posting]),
    Transfer(:final source, :final destination) => _posted([source, destination]),
    AccountCurrency(:final accountId) => [accountId],
    OccurrenceState(:final planId) => [planId],
    _ => const [],
  };

  static Iterable<String> _posted(List<Posting> postings) => [
    for (final p in postings) ...[p.accountId, DerivedIds.accountCurrency(p.accountId, p.currency)],
  ];

  static Set<String> _disputed(ZenCollection<GeneratedMessage> collection) =>
      switch (collection.conflicts()) {
        ZenSuccess(:final data) => {for (final conflict in data) conflict.id},
        // The snapshot has just read this collection, so this is not reached; nothing is offered
        // about a collection that cannot be read.
        ZenFailure(:final error) => throw StateError('conflicts of ${collection.name}: $error'),
      };

  /// Deletes the rows of [gone] as one write, and the default-account setting that names one. An
  /// account, a currency or a category that something not in [gone] still uses stays, as the ledger
  /// refuses to delete one, with everything on it ([_spread]), and stays in the issue; refused when nothing else is left to remove.
  static Future<ZenResult<Object?>> _remove(PrudentLocalStore store, _Gone gone) {
    final StoreSnapshot snapshot;
    switch (StoreSnapshot.read(store)) {
      case ZenSuccess(:final data):
        snapshot = data;
      case ZenFailure(:final error):
        return Future.value(ZenResult.err(error));
    }
    final rows = _spread(gone.rows, const {}, (leaving) => _used(snapshot, leaving));
    if (rows.isEmpty) return Future.value(ZenResult.err(IntegrityRefusals.stillUsedError));
    final batch = StoreBatch(store);
    _each(rows, gone, store, (row, expect) => row.kind.delete(batch, row.id, expect), (now) {
      return _used(now, rows).isEmpty ? null : _issueGone();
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

  /// The accounts, account currencies and categories of [rows] that something outside [rows] uses. An
  /// account in use keeps all its currencies.
  static Set<String> _used(StoreSnapshot now, List<_Row> rows) {
    final leaving = {for (final row in rows) row.id};
    final accounts = <String>{};
    final used = <String>{};
    for (final r in now.records.values) {
      if (leaving.contains(r.id)) continue;
      accounts.add(r.posting.accountId);
      used.add(DerivedIds.accountCurrency(r.posting.accountId, r.posting.currency));
      if (r.hasCategoryId()) used.add(r.categoryId);
    }
    for (final t in now.transfers.values) {
      if (leaving.contains(t.id)) continue;
      for (final p in [t.source, t.destination]) {
        accounts.add(p.accountId);
        used.add(DerivedIds.accountCurrency(p.accountId, p.currency));
      }
    }
    for (final p in now.plans.values) {
      if (leaving.contains(p.id)) continue;
      accounts.add(p.posting.accountId);
      used
        ..add(DerivedIds.accountCurrency(p.posting.accountId, p.posting.currency))
        ..add(p.categoryId);
    }
    for (final c in now.accountCurrencies.values) {
      if (!leaving.contains(c.id)) accounts.add(c.accountId);
    }
    for (final b in now.budgets.values) {
      if (!leaving.contains(b.id)) used.add(b.categoryId);
    }
    for (final r in now.budgetResets.values) {
      used.add(r.categoryId);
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
