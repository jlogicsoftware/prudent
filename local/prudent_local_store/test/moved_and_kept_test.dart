// One imported record moved to another account on one device while another device edits it, offline.
// The move writes a new record (its id is derived from the statement key and the account) and deletes
// the old one, so the sync asks about the old one: deleted there, edited here. Settled as "keep", the
// payment stands in both accounts. Two real encrypted stores syncing through a folder; synthetic data.
import 'package:fixnum/fixnum.dart';
import 'package:prudent_local_store/prudent_local_store.dart';
import 'package:prudent_proto/generated/prudent/v1/accounts.pb.dart' as wire;
import 'package:prudent_proto/generated/prudent/v1/categories.pb.dart' as wire;
import 'package:prudent_proto/generated/prudent/v1/records.pb.dart' as wire;
import 'package:test/test.dart';

import 'support/two_devices.dart';

const ok = Device.ok;

void main() {
  late TwoDevices devices;
  late String bank;
  late String cash;
  late String food;
  late String row;

  final fingerprint = 'v1:${'a' * 64}';

  Future<String> account(String name) async => ok(
    await Ledger(devices.laptop.store).createAccount(
      wire.CreateAccountRequest(
        name: name,
        type: wire.AccountType.ACCOUNT_TYPE_CHECKING,
        isActive: true,
        balances: [wire.CurrencyBalance(currency: 'PLN', amountMinor: Int64(10000))],
      ),
    ),
  ).value.id;

  /// The statement row as an import writes it: −10.00 in the bank account.
  Record imported() => Record(
    id: DerivedIds.imported(bank, fingerprint, 1),
    title: 'Bread',
    posting: Posting(accountId: bank, currency: 'PLN', amountMinor: Int64(-1000)),
    date: '2026-11-02',
    categoryId: food,
    importKey: ImportKey(fingerprint: fingerprint, occurrence: 1),
  );

  setUp(() async {
    devices = await TwoDevices.create(withTablet: true);
    bank = await account('Bank');
    cash = await account('Cash');
    food = ok(
      await Ledger(devices.laptop.store).createCategory(
        wire.CreateCategoryRequest(
          title: 'Food',
          iconKey: 'food',
          kind: wire.CategoryKind.CATEGORY_KIND_EXPENSE,
        ),
      ),
    ).id;
    row = ok(await devices.laptop.store.putRecord(imported())).id;
    await devices.sync();
  });

  tearDown(() => devices.dispose());

  Future<String> update(Device on, String id, {String? to, String? note}) async => ok(
    await Ledger(on.store).updateRecord(
      id,
      wire.UpdateRecordRequest(
        title: 'Bread',
        amountMinor: Int64(-1000),
        currency: 'PLN',
        date: '2026-11-02',
        accountId: to ?? bank,
        categoryId: food,
        note: note,
      ),
    ),
  ).id;

  Future<(int, int)> balances(Device on) async {
    final ledger = Ledger(on.store);
    return (
      ok(await ledger.accountBalances(bank)).minor['PLN']!,
      ok(await ledger.accountBalances(cash)).minor['PLN']!,
    );
  }

  Set<String> ids(Device on) => {for (final r in ok(on.store.records.list())) r.id};

  List<IntegrityIssue> issues(Device on) => ok(on.integrity().evaluate()).toList();

  /// Laptop moves the row to Cash, the phone writes a note on it, and the person keeps the noted one.
  Future<String> movedAndKept() async {
    final moved = await update(devices.laptop, row, to: cash);
    await update(devices.phone, row, note: 'for the party');
    await devices.sync();
    final conflict = ok(devices.phone.store.records.conflicts()).single;
    expect(conflict.id, row);
    expect(conflict.isDeleteConflict, isTrue);
    final edited = conflict.sides.singleWhere((s) => !s.isDelete).value;
    ok(await devices.phone.store.records.resolve(row, edited));
    await devices.sync();
    return moved;
  }

  test('a record moved on one device and kept on another is asked about on every device', () async {
    final moved = await movedAndKept();
    for (final device in devices.all) {
      expect(ids(device), {row, moved}, reason: device.name);
      // −10.00 in both accounts: the payment is counted twice.
      expect(await balances(device), (9000, 9000), reason: device.name);
      expect(ok(device.store.records.conflicts()), isEmpty, reason: device.name);
      expect(issues(device).map((i) => i.code), ['record.moved_and_kept'], reason: device.name);
    }
  });

  IntegrityIssue issueOn(Device on) =>
      issues(on).singleWhere((i) => i.code == 'record.moved_and_kept');

  Future<void> deleteOne(Device on, String id) async =>
      ok(await issueOn(on).actions.single.run(id));

  void expectNothingToAsk() {
    for (final device in devices.all) {
      expect(ok(device.store.records.conflicts()), isEmpty, reason: device.name);
      expect(issues(device), isEmpty, reason: device.name);
    }
  }

  test('either one can be deleted, and the payment is then counted once everywhere', () async {
    final moved = await movedAndKept();
    expect(issueOn(devices.tablet!).actions.single.choices, unorderedEquals([row, moved]));
    await deleteOne(devices.tablet!, row);
    await devices.sync();
    for (final device in devices.all) {
      expect(ids(device), {moved}, reason: device.name);
      expect(await balances(device), (10000, 9000), reason: device.name);
    }
    expectNothingToAsk();
  });

  test('the original can be the one that stays', () async {
    final moved = await movedAndKept();
    await deleteOne(devices.laptop, moved);
    await devices.sync();
    for (final device in devices.all) {
      expect(await balances(device), (9000, 10000), reason: device.name);
      expect(ok(device.store.records.get(row)).note, 'for the party', reason: device.name);
    }
    expectNothingToAsk();
  });

  test('the same choice on two devices offline is one answer', () async {
    await movedAndKept();
    await deleteOne(devices.laptop, row);
    await deleteOne(devices.phone, row);
    await devices.sync();
    for (final device in devices.all) {
      expect(await balances(device), (10000, 9000), reason: device.name);
    }
    expectNothingToAsk();
  });

  test('opposite choices on two devices offline are asked about, never both lost', () async {
    final moved = await movedAndKept();
    await deleteOne(devices.laptop, row);
    await deleteOne(devices.phone, moved);
    await devices.sync();
    for (final device in devices.all) {
      final conflicts = ok(device.store.records.conflicts());
      expect({for (final c in conflicts) c.id}, {row, moved}, reason: device.name);
      expect(conflicts.every((c) => c.isDeleteConflict), isTrue, reason: device.name);
      // The conflicts are the question; the issue does not ask it a second time.
      expect(issues(device), isEmpty, reason: device.name);
    }
    // Keeping both by mistake brings the issue back.
    final records = devices.tablet!.store.records;
    for (final conflict in ok(records.conflicts())) {
      ok(await records.resolve(conflict.id, conflict.sides.firstWhere((s) => !s.isDelete).value));
    }
    await devices.sync();
    for (final device in devices.all) {
      expect(issueOn(device).actions, hasLength(1), reason: device.name);
    }
  });

  test('a choice made on a list that is out of date changes nothing', () async {
    final moved = await movedAndKept();
    final shown = issueOn(devices.phone);
    await deleteOne(devices.laptop, moved);
    await devices.sync();
    for (final id in [row, moved]) {
      final refused = await shown.actions.single.run(id);
      expect(refused.errorOrNull?.internalData?['code'], IntegrityRefusals.issueGone);
    }
    expect(ids(devices.phone), {row});
  });

  test('a choice made before the other record was edited changes nothing', () async {
    final moved = await movedAndKept();
    final shown = issueOn(devices.phone);
    await update(devices.phone, moved, to: cash, note: 'mine');
    for (final id in [row, moved]) {
      final refused = await shown.actions.single.run(id);
      expect(refused.errorOrNull?.internalData?['code'], IntegrityRefusals.issueGone);
    }
    expect(ids(devices.phone), {row, moved});
  });

  test('a choice made before a sync put the other record in conflict changes nothing', () async {
    final moved = await movedAndKept();
    await update(devices.phone, moved, to: cash, note: 'mine');
    final shown = issueOn(devices.phone);
    ok(await Ledger(devices.laptop.store).deleteRecord(moved));
    await devices.sync();
    expect(ok(devices.phone.store.records.conflicts()).single.id, moved);
    for (final id in [row, moved]) {
      final refused = await shown.actions.single.run(id);
      expect(refused.errorOrNull?.internalData?['code'], IntegrityRefusals.issueGone);
    }
    expect(ids(devices.phone), contains(row));
  });

  test('an edit elsewhere of the one deleted here is asked about', () async {
    final moved = await movedAndKept();
    await deleteOne(devices.laptop, moved);
    await update(devices.phone, moved, to: cash, note: 'mine');
    await devices.sync();
    for (final device in devices.all) {
      expect(ok(device.store.records.conflicts()).single.id, moved, reason: device.name);
    }
  });

  test('while the original is in conflict only the conflict is shown', () async {
    await update(devices.laptop, row, to: cash);
    await update(devices.phone, row, note: 'for the party');
    await devices.sync();
    for (final device in devices.all) {
      expect(ok(device.store.records.conflicts()), hasLength(1), reason: device.name);
      expect(issues(device), isEmpty, reason: device.name);
    }
  });

  group('the statement imported again after the move, and the row moved again:', () {
    late String first;
    late String second;

    /// The original, and two forms of it in Cash; −10.00 in Bank and −20.00 in Cash.
    Future<void> three() async {
      first = await update(devices.laptop, row, to: cash);
      ok(await devices.laptop.store.putRecord(imported()));
      expect(issueOn(devices.laptop).actions.single.choices, unorderedEquals([row, first]));
      second = await update(devices.laptop, row, to: cash);
      ok(await devices.laptop.store.putRecord(imported()));
      await devices.sync();
    }

    Future<void> countedOnce() async {
      for (final device in devices.all) {
        expect(await balances(device), (10000, 9000), reason: device.name);
      }
      expectNothingToAsk();
    }

    test('two moved forms are asked about though the original is gone', () async {
      first = await update(devices.laptop, row, to: cash);
      ok(await devices.laptop.store.putRecord(imported()));
      second = await update(devices.laptop, row, to: cash);
      expect(await balances(devices.laptop), (10000, 8000));
      await devices.sync();
      for (final device in devices.all) {
        expect(
          issueOn(device).actions.single.choices,
          unorderedEquals([first, second]),
          reason: device.name,
        );
      }
      await deleteOne(devices.phone, second);
      await devices.sync();
      await countedOnce();
    });

    test('with the original deleted first, the two that are left are asked about', () async {
      await three();
      expect(issueOn(devices.phone).actions.single.choices, unorderedEquals([row, first, second]));
      await deleteOne(devices.phone, row);
      expect(issueOn(devices.phone).actions.single.choices, unorderedEquals([first, second]));
      await deleteOne(devices.phone, first);
      await devices.sync();
      await countedOnce();
    });

    test('three different choices on three devices lose nothing', () async {
      await three();
      await deleteOne(devices.laptop, row);
      await deleteOne(devices.phone, first);
      await deleteOne(devices.tablet!, second);
      await devices.sync();
      for (final device in devices.all) {
        expect(
          {for (final c in ok(device.store.records.conflicts())) c.id},
          {row, first, second},
          reason: device.name,
        );
      }
    });

    test('a moved form in conflict is asked about once it is settled', () async {
      await three();
      await update(devices.laptop, second, to: cash, note: 'one');
      await update(devices.phone, second, to: cash, note: 'two');
      await devices.sync();
      expect(issueOn(devices.phone).actions.single.choices, unorderedEquals([row, first]));
      await deleteOne(devices.phone, row);
      expect(issues(devices.phone), isEmpty);
      final records = devices.phone.store.records;
      ok(await records.resolve(second, ok(records.conflictFor(second))!.sides.first.value));
      await devices.sync();
      for (final device in devices.all) {
        expect(
          issueOn(device).actions.single.choices,
          unorderedEquals([first, second]),
          reason: device.name,
        );
      }
    });
  });

  test(
    'the original deleted here and moved again there leaves two moved forms, asked about',
    () async {
      final moved = await movedAndKept();
      await deleteOne(devices.laptop, row);
      final again = await update(devices.phone, row, to: cash);
      await devices.sync();
      for (final device in devices.all) {
        expect(await balances(device), (10000, 8000), reason: device.name);
        expect(
          issueOn(device).actions.single.choices,
          unorderedEquals([moved, again]),
          reason: device.name,
        );
      }
    },
  );

  test('the original moved again on two devices offline leaves two, asked about', () async {
    final moved = await movedAndKept();
    final one = await update(devices.laptop, row, to: cash);
    final other = await update(devices.phone, row, to: cash);
    // The second move writes one record, whichever device made it (ADR-198).
    expect(one, other);
    await devices.sync();
    for (final device in devices.all) {
      expect(await balances(device), (10000, 8000), reason: device.name);
      expect(
        issueOn(device).actions.single.choices,
        unorderedEquals([moved, one]),
        reason: device.name,
      );
    }
  });

  test('imported again and moved on two devices, one of which had deleted the first moved form, '
      'is asked about', () async {
    final first = await update(devices.laptop, row, to: cash);
    await devices.sync();
    ok(await Ledger(devices.laptop.store).deleteRecord(first));
    // As an import writes it: how many were made from this row, as far as the device can see.
    ok(await devices.laptop.store.putRecord(imported()));
    ok(await devices.phone.store.putRecord(imported()..rekeyedBefore = Int64(1)));
    final onLaptop = await update(devices.laptop, row, to: cash);
    final onPhone = await update(devices.phone, row, to: cash);
    expect((onLaptop, onPhone), (first, DerivedIds.rekeyed(row, 2)));
    await devices.sync();
    for (final device in devices.all) {
      expect(await balances(device), (10000, 8000), reason: device.name);
      expect(
        issueOn(device).actions.single.choices,
        unorderedEquals([first, onPhone]),
        reason: device.name,
      );
    }
  });

  test('a move alone, on one device or on two, is not asked about', () async {
    await update(devices.laptop, row, to: cash);
    await update(devices.phone, row, to: cash);
    await devices.sync();
    for (final device in devices.all) {
      expect(await balances(device), (10000, 9000), reason: device.name);
    }
    expectNothingToAsk();
  });

  test(
    'an imported record on a deleted account is not offered a move, which the store refuses',
    () async {
      final store = devices.laptop.store;
      ok(await store.deleteAccount(bank));
      final issue = issues(devices.laptop)
          .singleWhere((i) => i.code == 'reference.record_account_missing');
      expect(issue.actions.map((a) => a.code), ['delete_record', 'recreate_account']);
      final stored = ok(store.records.get(row));
      final refused = await store.putRecord(
        stored.deepCopy()..posting = (stored.posting.deepCopy()..accountId = cash),
      );
      expect(refused.isSuccess, isFalse);
      expect(ok(store.records.get(row)).posting.accountId, bank);
    },
  );
}
