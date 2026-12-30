// Two devices that each move in an export of one history, where the server deleted something between
// the two exports (ADR-198).
import 'package:fixnum/fixnum.dart';
import 'package:prudent_local_store/prudent_local_store.dart';
import 'package:prudent_proto/generated/prudent/v1/accounts.pb.dart' as wire;
import 'package:prudent_proto/generated/prudent/v1/plans.pb.dart' as wire;
import 'package:prudent_proto/generated/prudent/v1/privacy.pb.dart' as wire;
import 'package:prudent_proto/generated/prudent/v1/records.pb.dart' as wire;
import 'package:test/test.dart';
import 'package:zen_core/zen_core.dart';

import 'support/export_builder.dart';
import 'support/two_devices.dart';

T ok<T>(ZenResult<T> result) => Device.ok(result);

/// [older] a day later, after [change].
wire.DataExport later(wire.DataExport older, void Function(wire.DataExport e) change) {
  final next = older.deepCopy()..exportedAtMs = older.exportedAtMs + 86400000;
  change(next);
  return next;
}

/// Removes [record] and gives its amount back to its account, as the server's delete does.
void drop(wire.DataExport e, String record) {
  final r = e.records.firstWhere((r) => r.id == record);
  e.records.remove(r);
  for (final a in e.accounts.where((a) => a.id == r.accountId)) {
    final balance = a.balances.firstWhere((b) => b.currency == r.currency);
    balance.amountMinor -= r.amountMinor;
  }
}

Future<void> moveIn(Device device, wire.DataExport export) async =>
    expect(await MoveIn(device.store).run(export), isA<MovedIn>(), reason: device.name);

IntegrityIssue? issueOn(Device device) =>
    ok(device.integrity().evaluate()).where((i) => i.code == 'move_in.rows_gone').firstOrNull;

IntegrityIssue? twiceOn(Device device) =>
    ok(device.integrity().evaluate()).where((i) => i.code == 'move_in.rows_twice').firstOrNull;

/// Gives [account] a currency through the ledger, as the account form does.
Future<void> giveCurrency(Device device, String account, String currency, int minor) async {
  final ledger = Ledger(device.store);
  final current = ok(await ledger.listAccounts()).value.accounts
      .singleWhere((a) => a.id == ExportBuilder.local(account));
  ok(
    await ledger.updateAccount(
      current.id,
      wire.UpdateAccountRequest(
        name: current.name,
        type: current.type,
        isActive: true,
        includeInTotal: true,
        includeInOverview: true,
        balances: [
          ...current.balances,
          wire.CurrencyBalance(currency: currency, amountMinor: Int64(minor)),
        ],
      ),
    ),
  );
}

Future<ZenResult<Object?>> act(Device device, String code, [IntegrityIssue? shown]) =>
    (shown ?? issueOn(device)!).actions.singleWhere((a) => a.code == code).run();

Future<int> balance(Device device, String account, [String currency = 'PLN']) async =>
    ok(await Ledger(device.store).listAccounts()).value.accounts
        .singleWhere((a) => a.id == ExportBuilder.local(account))
        .balances
        .singleWhere((b) => b.currency == currency)
        .amountMinor
        .toInt();

int conflicts(Device device) =>
    ok(device.store.records.conflicts()).length + ok(device.store.accounts.conflicts()).length;

void main() {
  late TwoDevices devices;
  late ExportBuilder b;
  setUp(() async {
    devices = await TwoDevices.create(withTablet: true);
    b = ExportBuilder();
  });
  tearDown(() => devices.dispose());

  /// The older export on the laptop, the newer on the phone, then a sync.
  Future<void> met(wire.DataExport older, wire.DataExport newer) async {
    await moveIn(devices.laptop, older);
    await moveIn(devices.phone, newer);
    await devices.sync();
  }

  Future<(String account, wire.Record gone)> oneRecordGone() async {
    final wallet = b.account('Wallet', {'PLN': 10000});
    final gone = b.record(wallet, 'PLN', -1000);
    b.record(wallet, 'PLN', -500);
    final older = b.build();
    await met(older, later(older, (e) => drop(e, gone.id)));
    return (wallet, gone);
  }

  group('a deleted record', () {
    test('is one issue on every device; removing it gives the newer balance everywhere', () async {
      final (wallet, gone) = await oneRecordGone();
      for (final device in devices.all) {
        expect(issueOn(device)!.facts, {
          'count': '1',
          'records': '1',
          'sample': ExportBuilder.local(gone.id),
        });
      }
      expect(await balance(devices.phone, wallet), 8500);
      ok(await act(devices.phone, 'remove_moved_rows'));
      await devices.sync();
      for (final device in devices.all) {
        expect(await balance(device, wallet), 9500);
        expect(ok(device.integrity().evaluate()), isEmpty);
        expect(conflicts(device), 0);
      }
    });

    test('kept stays, is not asked about again after an edit, and is asked about by a newer export '
        'that still lacks it', () async {
      final wallet = b.account('Wallet', {'PLN': 10000});
      final food = b.category('Food');
      final gone = b.record(wallet, 'PLN', -1000, category: food);
      final older = b.build();
      final newer = later(older, (e) => drop(e, gone.id));
      await moveIn(devices.laptop, older);
      await moveIn(devices.phone, newer);
      for (var i = 0; i < 2; i++) {
        await devices.laptop.syncNow();
        await devices.phone.syncNow();
      }
      ok(await act(devices.laptop, 'keep_moved_rows'));
      expect(issueOn(devices.laptop), isNull);
      ok(
        await Ledger(devices.laptop.store).updateRecord(
          ExportBuilder.local(gone.id),
          wire.UpdateRecordRequest(
            title: 'Rye bread',
            amountMinor: Int64(-1100),
            currency: 'PLN',
            date: '2026-10-01',
            accountId: ExportBuilder.local(wallet),
            categoryId: ExportBuilder.local(food),
          ),
        ),
      );
      expect(issueOn(devices.laptop), isNull);
      await moveIn(devices.tablet!, later(newer, (_) {}));
      await devices.sync();
      for (final device in devices.all) {
        expect(await balance(device, wallet), 8900);
        expect(issueOn(device), isNotNull, reason: device.name);
      }
    });

    test(
      'kept on one device and removed on the other, offline, is a conflict, not a loss',
      () async {
        final (_, gone) = await oneRecordGone();
        ok(await act(devices.laptop, 'keep_moved_rows'));
        ok(await act(devices.phone, 'remove_moved_rows'));
        await devices.sync();
        for (final device in devices.all) {
          expect(ok(device.store.records.conflicts()).map((c) => c.id), [
            ExportBuilder.local(gone.id),
          ], reason: device.name);
        }
      },
    );

    test('kept or removed on both devices is settled with no question', () async {
      await oneRecordGone();
      ok(await act(devices.laptop, 'remove_moved_rows'));
      ok(await act(devices.phone, 'remove_moved_rows'));
      await devices.sync();
      for (final device in devices.all) {
        expect(ok(device.integrity().evaluate()), isEmpty);
        expect(conflicts(device), 0);
      }
    });

    test('edited since the issue was shown is not removed', () async {
      final (_, gone) = await oneRecordGone();
      final shown = issueOn(devices.laptop)!;
      final record = ok(devices.laptop.store.records.get(ExportBuilder.local(gone.id)));
      ok(await devices.laptop.store.putRecord(record.deepCopy()..note = 'mine'));
      final refused = await act(devices.laptop, 'remove_moved_rows', shown);
      expect(refused.errorOrNull?.internalData?['code'], IntegrityRefusals.issueGone);
      expect(ok(devices.laptop.store.records.get(record.id)).note, 'mine');
    });

    test('that a still newer export has again is not removed', () async {
      final wallet = b.account('Wallet', {'PLN': 10000});
      final gone = b.record(wallet, 'PLN', -1000);
      final older = b.build();
      final newer = later(older, (e) => drop(e, gone.id));
      await met(older, newer);
      final shown = issueOn(devices.laptop)!;
      final newest = older.deepCopy()..exportedAtMs = newer.exportedAtMs + 1;
      final other = await TwoDevices.create();
      addTearDown(other.dispose);
      await moveIn(other.laptop, newest);
      final batch = StoreBatch(devices.laptop.store);
      for (final part in ok(other.laptop.store.movedRows.list())) {
        batch.addMovedRows(part);
      }
      ok(await devices.laptop.store.writeAll(batch));
      expect(issueOn(devices.laptop), isNull);
      final refused = await act(devices.laptop, 'remove_moved_rows', shown);
      expect(refused.errorOrNull?.internalData?['code'], IntegrityRefusals.issueGone);
    });
  });

  test('an account deleted with its records goes whole, the default setting with it', () async {
    final wallet = b.account('Wallet', {'PLN': 10000});
    final old = b.account('Old', {'PLN': 5000, 'EUR': 100}, isDefault: true);
    b.record(old, 'PLN', -700);
    b.correction(old, 'EUR', 50);
    b.transfer(old, 'PLN', wallet, 'PLN', 300);
    final older = b.build();
    final newer = later(older, (e) {
      for (final r in e.records.where((r) => r.accountId == old || r.hasTransferId()).toList()) {
        drop(e, r.id);
      }
      e.accounts.removeWhere((a) => a.id == old);
    });
    await met(older, newer);
    final facts = issueOn(devices.phone)!.facts;
    expect(facts['count'], '6');
    expect(
      [facts['accounts'], facts['account_currencies'], facts['records'], facts['transfers']],
      ['1', '2', '2', '1'],
    );
    ok(await act(devices.phone, 'remove_moved_rows'));
    await devices.sync();
    for (final device in devices.all) {
      expect(ok(device.store.accounts.list()).map((a) => a.name), ['Wallet']);
      expect(await balance(device, wallet), 10000);
      expect(ok(device.integrity().evaluate()), isEmpty, reason: device.name);
    }
  });

  test('a correction and a transfer can be kept, though neither is ever edited', () async {
    final wallet = b.account('Wallet', {'PLN': 10000});
    final other = b.account('Other', {'PLN': 0});
    b.correction(wallet, 'PLN', 50);
    b.transfer(wallet, 'PLN', other, 'PLN', 300);
    final older = b.build();
    await met(
      older,
      later(older, (e) {
        for (final r in e.records.toList()) {
          drop(e, r.id);
        }
      }),
    );
    ok(await act(devices.phone, 'keep_moved_rows'));
    await devices.sync();
    for (final device in devices.all) {
      expect(ok(device.integrity().evaluate()), isEmpty);
      expect(await balance(device, wallet), 9750);
    }
  });

  test(
    'a dropped currency, a budget, a category, a plan and a skip are named; a read mark is not',
    () async {
      final wallet = b.account('Wallet', {'PLN': 10000, 'EUR': 0});
      final food = b.category('Food');
      final unused = b.category('Unused');
      b.budget(food, '2026-10', 'PLN', 40000);
      final gym = b.plan(wallet, 'PLN', -5000, food, '2026-10-01');
      final rent = b.plan(wallet, 'PLN', -9000, food, '2026-10-01');
      final skipped = b.occurrence(
        rent,
        '2026-10-01',
        wire.OccurrenceStatus.OCCURRENCE_STATUS_SKIPPED,
      );
      final read = b.occurrence(
        rent,
        '2026-11-01',
        wire.OccurrenceStatus.OCCURRENCE_STATUS_PLANNED,
      );
      b.occurrenceRead(read, 1790000000000);
      final older = b.build();
      await met(
        older,
        later(older, (e) {
          e.accounts.single.balances.removeWhere((x) => x.currency == 'EUR');
          e.categories.removeWhere((c) => c.id == unused);
          e.budgets.clear();
          e.plans.removeWhere((p) => p.id == gym);
          e.occurrences.firstWhere((o) => o.id == skipped.id).status =
              wire.OccurrenceStatus.OCCURRENCE_STATUS_PLANNED;
          e.occurrenceReads.clear();
        }),
      );
      final facts = {...issueOn(devices.phone)!.facts}..remove('sample');
      expect(facts, {
        'count': '5',
        'plans': '1',
        'budgets': '1',
        'categories': '1',
        'account_currencies': '1',
        'occurrences': '1',
      });
      ok(await act(devices.laptop, 'remove_moved_rows'));
      await devices.sync();
      for (final device in devices.all) {
        expect(ok(device.integrity().evaluate()), isEmpty);
        expect(ok(device.store.plans.list()), hasLength(1));
      }
    },
  );

  test('an account something new still uses stays with all that is on it; the rest goes', () async {
    final wallet = b.account('Wallet', {'PLN': 10000});
    final old = b.account('Old', {'PLN': 5000});
    b.record(old, 'PLN', -700);
    b.transfer(old, 'PLN', wallet, 'PLN', 300);
    final alone = b.record(wallet, 'PLN', -1);
    final older = b.build();
    final newer = later(older, (e) {
      for (final r in e.records.toList()) {
        drop(e, r.id);
      }
      e.accounts.removeWhere((a) => a.id == old);
    });
    await met(older, newer);
    final laptop = devices.laptop.store;
    final added = ok(
      await laptop.putRecord(
        Fixtures.record(laptop, accountId: ExportBuilder.local(old), amount: -100),
      ),
    );
    expect(await balance(devices.laptop, old), 3900);
    expect(issueOn(devices.laptop)!.facts['count'], '5');
    ok(await act(devices.laptop, 'remove_moved_rows'));
    expect(await balance(devices.laptop, old), 3900);
    expect(laptop.records.get(ExportBuilder.local(alone.id)).dataOrNull, isNull);
    expect(issueOn(devices.laptop)!.facts['count'], '4');
    final refused = await act(devices.laptop, 'remove_moved_rows');
    expect(refused.errorOrNull?.internalData?['code'], IntegrityRefusals.stillUsed);
    ok(await laptop.deleteRecord(added.id));
    ok(await act(devices.laptop, 'remove_moved_rows'));
    expect(ok(laptop.accounts.list()).map((a) => a.id), [ExportBuilder.local(wallet)]);
    expect(await balance(devices.laptop, wallet), 10000);
    expect(ok(devices.laptop.integrity().evaluate()), isEmpty);
  });

  test(
    'a currency added on a device is named with its account, so keeping one keeps the other',
    () async {
      b.account('Wallet', {'PLN': 10000});
      final old = b.account('Old', {'PLN': 5000});
      final older = b.build();
      await met(older, later(older, (e) => e.accounts.removeWhere((a) => a.id == old)));
      ok(
        await devices.laptop.store.putAccountCurrency(
          Fixtures.currency(ExportBuilder.local(old), 'EUR', opening: 50000, position: 1),
        ),
      );
      await devices.sync();
      expect(issueOn(devices.phone)!.facts['count'], '3');
      ok(await act(devices.laptop, 'keep_moved_rows'));
      ok(await act(devices.phone, 'remove_moved_rows'));
      await devices.sync();
      for (final device in devices.all) {
        expect(ok(device.store.accounts.conflicts()), hasLength(1));
        expect(ok(device.store.accountCurrencies.conflicts()), hasLength(2), reason: device.name);
      }
    },
  );

  test('a currency and a skip made after the sync are kept with their account and plan', () async {
    final wallet = b.account('Wallet', {'PLN': 10000});
    final old = b.account('Old', {'PLN': 5000});
    final gym = b.plan(wallet, 'PLN', -5000, b.category('Food'), '2026-10-01');
    final older = b.build();
    await met(
      older,
      later(older, (e) {
        e.accounts.removeWhere((a) => a.id == old);
        e.plans.clear();
        e.occurrences.clear();
      }),
    );
    await giveCurrency(devices.laptop, old, 'EUR', 50000);
    final skip = DerivedIds.occurrence(ExportBuilder.local(gym), '2026-10-01');
    ok(await PlanLedger(devices.laptop.store).skip(skip, asOf: DateTime.utc(2026, 10, 2)));
    await devices.sync();
    ok(await act(devices.laptop, 'keep_moved_rows'));
    ok(await act(devices.phone, 'remove_moved_rows'));
    await devices.sync();
    for (final device in devices.all) {
      expect(ok(device.store.accountCurrencies.conflicts()), hasLength(2), reason: device.name);
      expect(ok(device.store.occurrences.conflicts()).map((c) => c.id), contains(skip));
    }
  });

  test('an issue shown before something was added to an account keeps nothing', () async {
    b.account('Wallet', {'PLN': 10000});
    final old = b.account('Old', {'PLN': 5000});
    final older = b.build();
    await met(older, later(older, (e) => e.accounts.removeWhere((a) => a.id == old)));
    final shown = issueOn(devices.laptop)!;
    await giveCurrency(devices.phone, old, 'EUR', 50000);
    await devices.sync();
    final refused = await act(devices.laptop, 'keep_moved_rows', shown);
    expect(refused.errorOrNull?.internalData?['code'], IntegrityRefusals.issueGone);
    expect(issueOn(devices.laptop)!.facts['count'], '3');
  });

  test(
    'while something on an account is in conflict, nothing is asked about the account',
    () async {
      b.account('Wallet', {'PLN': 10000});
      final old = b.account('Old', {'PLN': 5000});
      b.record(old, 'PLN', -700);
      final older = b.build();
      await met(
        older,
        later(older, (e) {
          e.records.clear();
          e.accounts.removeWhere((a) => a.id == old);
        }),
      );
      await giveCurrency(devices.laptop, old, 'EUR', 50000);
      await giveCurrency(devices.phone, old, 'EUR', 60000);
      await devices.sync();
      for (final device in devices.all) {
        expect(ok(device.store.accountCurrencies.conflicts()), hasLength(1));
        expect(issueOn(device), isNull, reason: device.name);
      }
    },
  );

  test('a currency given again with nothing in it is asked about, for the older amount '
      'comes back', () async {
    final wallet = b.account('Wallet', {'PLN': 10000, 'EUR': 50000});
    final older = b.build();
    await moveIn(
      devices.phone,
      later(older, (e) => e.accounts.single.balances.removeWhere((x) => x.currency == 'EUR')),
    );
    await giveCurrency(devices.phone, wallet, 'EUR', 0);
    await moveIn(devices.laptop, older);
    await devices.sync();
    for (final device in devices.all) {
      expect(await balance(device, wallet, 'EUR'), 50000);
      expect(issueOn(device)!.facts, containsPair('account_currencies', '1'));
    }
  });

  test('a payment whose plan was deleted is a second copy, and can only be removed', () async {
    final wallet = b.account('Wallet', {'PLN': 100000});
    final food = b.category('Food');
    final rent = b.plan(wallet, 'PLN', -9000, food, '2026-10-01');
    final paid = b.confirmation(
      b.occurrence(rent, '2026-10-01', wire.OccurrenceStatus.OCCURRENCE_STATUS_COMPLETED),
    );
    final older = b.build();
    await met(
      older,
      later(older, (e) {
        e.plans.clear();
        e.occurrences.clear();
        e.records.singleWhere((r) => r.id == paid.id)
          ..clearPlanId()
          ..clearPlanOccurrenceId();
      }),
    );
    expect(await balance(devices.laptop, wallet), 82000);
    ok(await act(devices.phone, 'keep_moved_rows'));
    final twice = ok(devices.phone.integrity().evaluate()).single;
    expect(twice.code, 'move_in.rows_twice');
    expect(twice.actions.map((a) => a.code), ['remove_moved_copies']);
    ok(await twice.actions.single.run());
    await devices.sync();
    for (final device in devices.all) {
      expect(await balance(device, wallet), 91000);
      expect(ok(device.store.plans.list()), hasLength(1));
      expect(ok(device.integrity().evaluate()), isEmpty);
    }
  });

  group('a payment here under two ids', () {
    late String wallet;
    late wire.Record paid;
    late wire.DataExport newer;
    setUp(() async {
      wallet = b.account('Wallet', {'PLN': 100000});
      final rent = b.plan(wallet, 'PLN', -9000, b.category('Food'), '2026-10-01');
      paid = b.confirmation(
        b.occurrence(rent, '2026-10-01', wire.OccurrenceStatus.OCCURRENCE_STATUS_COMPLETED),
      );
      final older = b.build();
      newer = later(older, (e) {
        e.plans.clear();
        e.occurrences.clear();
        e.records.single
          ..clearPlanId()
          ..clearPlanOccurrenceId();
      });
      await moveIn(devices.laptop, older);
      await moveIn(devices.phone, newer);
    });

    test('whose newer form was deleted by hand is an ordinary row that can be kept', () async {
      await devices.sync();
      final shown = twiceOn(devices.laptop)!;
      ok(await devices.laptop.store.deleteRecord(ExportBuilder.local(paid.id)));
      expect(twiceOn(devices.laptop), isNull);
      expect(issueOn(devices.laptop)!.facts['records'], '1');
      final refused = await shown.actions.single.run();
      expect(refused.errorOrNull?.internalData?['code'], IntegrityRefusals.issueGone);
      ok(await act(devices.laptop, 'keep_moved_rows'));
      expect(await balance(devices.laptop, wallet), 91000);
      expect(ok(devices.laptop.integrity().evaluate()), isEmpty);
    });

    test('is not lost when each device removes the other form offline', () async {
      await devices.sync();
      ok(await devices.laptop.store.deleteRecord(ExportBuilder.local(paid.id)));
      ok(await twiceOn(devices.phone)!.actions.single.run());
      await devices.sync();
      for (final device in devices.all) {
        expect(ok(device.store.records.conflicts()).map((c) => c.id), [
          ExportBuilder.local(paid.id),
        ], reason: device.name);
      }
    });

    test('is still a copy, not a kept row, when a third export has neither', () async {
      await moveIn(devices.tablet!, later(newer, (e) => drop(e, paid.id)));
      await devices.sync();
      ok(await act(devices.laptop, 'keep_moved_rows'));
      expect(twiceOn(devices.laptop)!.facts['count'], '1');
      ok(await twiceOn(devices.laptop)!.actions.single.run());
      await devices.sync();
      for (final device in devices.all) {
        expect(await balance(device, wallet), 91000);
        // The newest export has no such payment at all, so what is left is asked about.
        expect(issueOn(device)!.facts['records'], '1');
        expect(twiceOn(device), isNull);
      }
    });
  });

  group('an imported record moved to another account on the server', () {
    late String wallet;
    late String other;
    late String food;
    late wire.Record row;
    late wire.DataExport older;
    late wire.DataExport newer;
    setUp(() {
      wallet = b.account('Wallet', {'PLN': 10000});
      other = b.account('Other', {'PLN': 0});
      food = b.category('Food');
      row = b.imported(
        wallet,
        'PLN',
        -1000,
        category: food,
        fingerprint: 'v1:${'a' * 64}',
        occurrence: 1,
      );
      older = b.build();
      newer = later(older, (e) {
        e.recordImportKeys.clear();
        e.records.singleWhere((r) => r.id == row.id).accountId = other;
        for (final a in e.accounts) {
          a.balances.single.amountMinor = Int64(a.id == wallet ? 10000 : -1000);
        }
      });
    });

    Future<void> moveToOther(Device device) async {
      final record = ok(device.store.records.list())
          .singleWhere((r) => r.posting.accountId == ExportBuilder.local(wallet));
      ok(
        await Ledger(device.store).updateRecord(
          record.id,
          wire.UpdateRecordRequest(
            title: 'Bread',
            amountMinor: Int64(-1000),
            currency: 'PLN',
            date: '2026-10-01',
            accountId: ExportBuilder.local(other),
            categoryId: ExportBuilder.local(food),
          ),
        ),
      );
    }

    Future<void> removedOnce(Device device) async {
      final twice = twiceOn(device)!;
      expect(twice.facts['count'], '1');
      ok(await twice.actions.single.run());
      expect(await balance(device, wallet), 10000);
      expect(await balance(device, other), -1000);
      expect(ok(device.integrity().evaluate()), isEmpty);
    }

    test('is a second copy', () async {
      await met(older, newer);
      await removedOnce(devices.phone);
    });

    test('is still one after the same move on a device, before the sync', () async {
      await moveIn(devices.laptop, older);
      await moveToOther(devices.laptop);
      await moveIn(devices.phone, newer);
      await devices.sync();
      expect(await balance(devices.phone, other), -2000);
      await removedOnce(devices.phone);
    });

    test('and moved on two devices offline is one record, not two', () async {
      await met(older, later(older, (_) {}));
      await moveToOther(devices.laptop);
      await moveToOther(devices.phone);
      await devices.sync();
      for (final device in devices.all) {
        expect(await balance(device, other), -1000, reason: device.name);
        expect(ok(device.store.records.list()), hasLength(1));
        expect(conflicts(device), 0);
      }
    });

    test('is still one after the same move on a device, after the sync', () async {
      await met(older, newer);
      await moveToOther(devices.laptop);
      await removedOnce(devices.laptop);
    });
  });

  group('a row made again under the id its key derives is not a deleted one:', () {
    late String wallet;
    late String food;
    setUp(() {
      wallet = b.account('Wallet', {'PLN': 100000});
      food = b.category('Food');
    });

    test('a budget', () async {
      b.budget(food, '2026-10', 'PLN', 40000);
      final older = b.build();
      await met(older, later(older, (e) => e.budgets.clear()));
      ok(await act(devices.phone, 'remove_moved_rows'));
      ok(
        await Ledger(devices.phone.store)
            .setBudget(ExportBuilder.local(food), '2026-10', 'PLN', 77700),
      );
      await devices.sync();
      for (final device in devices.all) {
        expect(ok(device.integrity().evaluate()), isEmpty, reason: device.name);
      }
    });

    test('a currency given to an account', () async {
      final older = b.build();
      older.accounts.single.balances.add(
        older.accounts.single.balances.single.deepCopy()
          ..currency = 'EUR'
          ..amountMinor = Int64(1),
      );
      final newer = later(older, (e) => e.accounts.single.balances.removeLast());
      await moveIn(devices.phone, newer);
      final ledger = Ledger(devices.phone.store);
      final account = ok(await ledger.listAccounts()).value.accounts.single;
      ok(
        await ledger.updateAccount(
          account.id,
          wire.UpdateAccountRequest(
            name: account.name,
            type: account.type,
            isActive: true,
            includeInTotal: true,
            includeInOverview: true,
            balances: [
              ...account.balances,
              account.balances.single.deepCopy()
                ..currency = 'EUR'
                ..amountMinor = Int64(1),
            ],
          ),
        ),
      );
      await moveIn(devices.laptop, older);
      await devices.sync();
      for (final device in devices.all) {
        expect(issueOn(device), isNull, reason: device.name);
      }
    });

    test('a payment confirmed and a skip made on the device with the newer export', () async {
      final rent = b.plan(wallet, 'PLN', -9000, food, '2026-10-01');
      final dates = ['2026-10-01', '2026-11-01'];
      final planned = [
        for (final date in dates)
          b.occurrence(rent, date, wire.OccurrenceStatus.OCCURRENCE_STATUS_PLANNED),
      ];
      final newer = b.build()..exportedAtMs += 1;
      planned[0].status = wire.OccurrenceStatus.OCCURRENCE_STATUS_COMPLETED;
      planned[1].status = wire.OccurrenceStatus.OCCURRENCE_STATUS_SKIPPED;
      b.confirmation(planned[0]);
      final older = b.build();
      await moveIn(devices.phone, newer);
      final plans = PlanLedger(devices.phone.store);
      final asOf = DateTime.utc(2026, 11, 10);
      String id(String date) => DerivedIds.occurrence(ExportBuilder.local(rent), date);
      ok(await plans.confirm(id(dates[0]), wire.ConfirmOccurrenceRequest(), asOf: asOf));
      ok(await plans.skip(id(dates[1]), asOf: asOf));
      await moveIn(devices.laptop, older);
      await devices.sync();
      for (final device in devices.all) {
        expect(issueOn(device), isNull, reason: device.name);
        expect(await balance(device, wallet), 91000);
      }
    });
  });

  test('an export with nothing left in it still says that everything was deleted', () async {
    b.account('Old', {'PLN': 5000});
    final older = b.build();
    await met(older, later(older, (e) => e.accounts.clear()));
    expect(issueOn(devices.phone)!.facts['count'], '2');
  });

  test(
    "Prudent Local's own copy writes no list, so it never makes a server row look deleted",
    () async {
      final wallet = b.account('Wallet', {'PLN': 10000});
      final gone = b.record(wallet, 'PLN', -1000);
      final older = b.build();
      final copy = later(older, (e) => e.clearProfile())..exportedAtMs += 1;
      b.record(wallet, 'PLN', -300);
      final newer = later(b.build(), (e) => drop(e, gone.id));
      await met(copy, newer);
      expect(ok(devices.laptop.store.movedRows.list()), hasLength(1));
      expect(issueOn(devices.laptop), isNull);
    },
  );

  test('a record added after the move is never named', () async {
    final wallet = b.account('Wallet', {'PLN': 10000});
    final export = b.build();
    await moveIn(devices.laptop, export);
    await moveIn(devices.phone, later(export, (_) {}));
    ok(
      await devices.laptop.store.putRecord(
        Fixtures.record(devices.laptop.store, accountId: ExportBuilder.local(wallet)),
      ),
    );
    await devices.sync();
    for (final device in devices.all) {
      expect(ok(device.integrity().evaluate()), isEmpty);
    }
  });

  test('the exports of two people are never compared', () async {
    b.account('Wallet', {'PLN': 100});
    final one = b.build();
    final other = later(one, (e) {
      e.accounts.clear();
      e.profile.createdAtMs += 1;
    });
    await met(one, other);
    for (final device in devices.both) {
      expect(issueOn(device), isNull);
    }
  });

  group('the stored list', () {
    final ids = [for (var i = 1; i <= 7; i++) i.toRadixString(16).padLeft(32, '0')];
    final rows = {'records': ids.sublist(0, 4), 'accounts': ids.sublist(4)};

    test('is cut into parts and read back only when all of them are here', () {
      final sources = {ids[0]: ids[5], ids[3]: ids[6]};
      final parts = MovedRowList.write(5, 'me', rows, recordSources: sources, perPart: 3);
      expect(parts, hasLength(3));
      expect(MovedRowList.read(parts.skip(1)), isEmpty);
      final list = MovedRowList.read(parts.reversed).single;
      expect(list.exportedAtMs, 5);
      expect(list.owner, 'me');
      expect(list.recordSources, sources);
      expect(list.rows, {for (final e in rows.entries) e.key: e.value.toSet()});
    });

    test('is not written for an export that carries no time', () {
      expect(MovedRowList.write(0, 'me', rows), isEmpty);
    });

    test('is written once', () async {
      final part = MovedRowList.write(5, 'me', rows).single;
      Future<ZenResult<void>> put(MovedRows value) =>
          devices.laptop.store.writeAll(StoreBatch(devices.laptop.store)..addMovedRows(value));
      ok(await put(part));
      expect((await put(part)).isSuccess, isFalse);
      expect((await put(part.deepCopy()..part = 2)).isSuccess, isFalse);
    });

    test('makes a store that holds nothing else count as not empty', () async {
      final part = MovedRowList.write(5, 'me', rows).single;
      ok(await devices.laptop.store.writeAll(StoreBatch(devices.laptop.store)..addMovedRows(part)));
      b.account('Wallet', {'PLN': 1});
      final result = await MoveIn(devices.laptop.store).run(b.build());
      expect((result as MoveInRefused).refusal.rule, MoveInRule.storeNotEmpty);
    });
  });
}
