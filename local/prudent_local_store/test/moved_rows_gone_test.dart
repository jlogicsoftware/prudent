// Two devices that each move in an export of one history, where the server deleted something between
// the two exports (ADR-198).
import 'package:fixnum/fixnum.dart';
import 'package:prudent_local_store/prudent_local_store.dart';
import 'package:prudent_proto/generated/prudent/v1/accounts.pb.dart' as wire;
import 'package:prudent_proto/generated/prudent/v1/budgets.pb.dart' as wire;
import 'package:prudent_proto/generated/prudent/v1/categories.pb.dart' as wire;
import 'package:prudent_proto/generated/prudent/v1/plans.pb.dart' as wire;
import 'package:prudent_proto/generated/prudent/v1/privacy.pb.dart' as wire;
import 'package:prudent_proto/generated/prudent/v1/records.pb.dart' as wire;
import 'package:test/test.dart';
import 'package:zen_core/zen_core.dart';
import 'package:zen_store/zen_store.dart';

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

final monthly = wire.Recurrence(
  frequency: wire.RecurrenceFrequency.RECURRENCE_FREQUENCY_MONTHLY,
  interval: 1,
  startDate: '2026-10-01',
  timeZone: 'Europe/Warsaw',
);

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

    for (final (code, left) in [('keep_moved_rows', 8500), ('remove_moved_rows', 9500)]) {
      test('settled alike on both devices ($code) is asked about no more', () async {
        final (wallet, _) = await oneRecordGone();
        ok(await act(devices.laptop, code));
        ok(await act(devices.phone, code));
        await devices.sync();
        for (final device in devices.all) {
          expect(ok(device.integrity().evaluate()), isEmpty);
          expect(conflicts(device), 0);
          expect(await balance(device, wallet), left);
        }
      });
    }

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

  // The newer export has no default account, and says so (StorePolicies.clearedByServer), so the
  // default is a question of its own and comes first: while it is open, the account is on one side of
  // a conflict and is not offered.
  for (final keepDefault in [true, false]) {
    test('an account deleted with its records goes whole, once the default is settled '
        '(${keepDefault ? 'as that account' : 'as none'})', () async {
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
      expect(issueOn(devices.phone), isNull);
      final settings = devices.phone.store.settings;
      final conflict = ok(settings.conflicts()).single;
      final chosen = conflict.sides.firstWhere(
        (s) => s.value!.hasDefaultAccountId() == keepDefault,
      );
      ok(await settings.resolve(conflict.id, chosen.value));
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
        expect(ok(device.store.settings.list()).single.hasDefaultAccountId(), isFalse);
        expect(ok(device.integrity().evaluate()), isEmpty, reason: device.name);
      }
    });
  }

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

  // The store shows one side of a conflict, the one written last; the person may choose the other. So
  // both orders are tried, and what either side names must stay.
  for (final last in ['older', 'newer']) {
    test(
      'what only one side of a conflict still uses is not offered; $last moved in last',
      () async {
        final wallet = b.account('Wallet', {'PLN': 10000});
        final old = b.account('Old', {'PLN': 5000});
        final [food, sport, other] = ['Food', 'Sport', 'Other'].map(b.category).toList();
        final paid = b.record(old, 'PLN', -700, category: food);
        final gym = b.plan(old, 'PLN', -5000, sport, '2026-10-01');
        final older = b.build();
        final newer = later(older, (e) {
          e.records.singleWhere((r) => r.id == paid.id)
            ..accountId = wallet
            ..categoryId = other;
          e.plans.singleWhere((p) => p.id == gym)
            ..accountId = wallet
            ..categoryId = other;
          e.accounts.removeWhere((a) => a.id == old);
          e.accounts.single.balances.single.amountMinor = Int64(9300);
          e.categories.removeWhere((c) => c.id == food || c.id == sport);
        });
        if (last == 'older') await moveIn(devices.phone, newer);
        await moveIn(devices.laptop, older);
        if (last == 'newer') await moveIn(devices.phone, newer);
        await devices.sync();
        for (final device in devices.all) {
          expect(conflicts(device), 1);
          expect(ok(device.store.plans.conflicts()), hasLength(1));
          expect(issueOn(device), isNull, reason: device.name);
        }
      },
    );
  }

  for (final last in ['older', 'newer']) {
    test('an account only one side of the settings names as default is not offered; $last moved in '
        'last', () async {
      final wallet = b.account('Wallet', {'PLN': 10000});
      final old = b.account('Old', {'PLN': 5000}, isDefault: true);
      final older = b.build();
      final newer = later(older, (e) {
        e.accounts.removeWhere((a) => a.id == old);
        e.accounts.single.isDefault = true;
      });
      if (last == 'older') await moveIn(devices.phone, newer);
      await moveIn(devices.laptop, older);
      if (last == 'newer') await moveIn(devices.phone, newer);
      await devices.sync();
      for (final device in devices.all) {
        expect(issueOn(device), isNull, reason: device.name);
      }
      final settings = devices.laptop.store.settings;
      final conflict = ok(settings.conflicts()).single;
      final chosen = conflict.sides
          .map((s) => s.value!)
          .firstWhere((s) => s.defaultAccountId == ExportBuilder.local(wallet));
      ok(await settings.resolve(conflict.id, chosen));
      expect(issueOn(devices.laptop)!.facts['accounts'], '1');
    });
  }

  group('is not removed while it is used:', () {
    late String wallet;
    late String old;
    late String food;
    setUp(() {
      wallet = b.account('Wallet', {'PLN': 10000});
      old = b.account('Old', {'PLN': 5000});
      food = b.category('Food');
    });

    Future<void> refused(
      void Function(wire.DataExport) gone,
      Future<Object?> Function() use,
    ) async {
      final older = b.build();
      await met(older, later(older, gone));
      await use();
      final result = await act(devices.laptop, 'remove_moved_rows');
      expect(result.errorOrNull?.internalData?['code'], IntegrityRefusals.stillUsed);
      expect(ok(devices.laptop.store.accounts.list()), hasLength(2));
      expect(ok(devices.laptop.store.categories.list()), hasLength(1));
    }

    void noFood(wire.DataExport e) => e.categories.clear();
    final november = (month: '2026-11', currency: 'PLN');

    test('a category with a budget', () async {
      await refused(noFood, () async {
        final ledger = Ledger(devices.laptop.store);
        return ok(
          await ledger.setBudget(ExportBuilder.local(food), november.month, november.currency, 1),
        );
      });
    });

    test('a category with a reset', () async {
      await refused(noFood, () async {
        final request = wire.ResetBudgetCarryOverRequest(
          categoryId: ExportBuilder.local(food),
          month: november.month,
          currency: november.currency,
        );
        return ok(await Ledger(devices.laptop.store).resetBudgetCarryOver(request));
      });
    });

    test('a category with a plan', () async {
      await refused(noFood, () async {
        final request = wire.CreatePlanRequest(
          title: 'Gym',
          amountMinor: Int64(-100),
          currency: 'PLN',
          accountId: ExportBuilder.local(wallet),
          categoryId: ExportBuilder.local(food),
          recurrence: monthly,
        );
        return ok(await PlanLedger(devices.laptop.store).createPlan(request));
      });
    });

    test('an account with a transfer', () async {
      await refused((e) => e.accounts.removeWhere((a) => a.id == old), () async {
        final request = wire.CreateTransferRequest(
          fromAmountMinor: Int64(100),
          fromCurrency: 'PLN',
          toAmountMinor: Int64(100),
          toCurrency: 'PLN',
          date: '2026-10-02',
          fromAccountId: ExportBuilder.local(wallet),
          toAccountId: ExportBuilder.local(old),
        );
        return ok(await Ledger(devices.laptop.store).createTransfer(request));
      });
    });
  });

  test('every row that was kept can be edited without being asked about again', () async {
    b.account('Wallet', {'PLN': 10000});
    final old = b.account('Old', {'PLN': 5000});
    final food = b.category('Food');
    b.budget(food, '2026-10', 'PLN', 40000);
    b.plan(old, 'PLN', -5000, food, '2026-10-01');
    final older = b.build();
    await met(
      older,
      later(older, (e) {
        e.accounts.removeWhere((a) => a.id == old);
        e.categories.clear();
        e.budgets.clear();
        e.plans.clear();
      }),
    );
    expect(issueOn(devices.laptop)!.facts['count'], '5');
    ok(await act(devices.laptop, 'keep_moved_rows'));
    final ledger = Ledger(devices.laptop.store);
    final [oldId, foodId] = [old, food].map(ExportBuilder.local).toList();
    final account = ok(await ledger.getAccount(oldId)).value;
    ok(
      await ledger.updateAccount(
        oldId,
        wire.UpdateAccountRequest(
          name: 'Older',
          type: account.type,
          isActive: true,
          includeInTotal: true,
          includeInOverview: true,
          balances: [account.balances.single.deepCopy()..amountMinor = Int64(7000)],
        ),
      ),
    );
    ok(
      await ledger.updateCategory(
        foodId,
        wire.UpdateCategoryRequest(title: 'Meals', iconKey: 'food'),
      ),
    );
    ok(await ledger.setBudget(foodId, '2026-10', 'PLN', 50000));
    final plans = PlanLedger(devices.laptop.store);
    final plan = ok(await plans.listPlans()).plans.single;
    ok(
      await plans.replacePlan(
        plan.id,
        wire.UpdatePlanRequest(
          title: 'Pool',
          amountMinor: Int64(-6000),
          currency: 'PLN',
          accountId: oldId,
          categoryId: foodId,
          recurrence: monthly,
        ),
      ),
    );
    await devices.sync();
    for (final device in devices.all) {
      expect(await balance(device, old), 7000);
      expect(ok(device.store.plans.list()).single.title, 'Pool');
      expect(ok(device.integrity().evaluate()), isEmpty, reason: device.name);
    }
  });

  test('an account and a category that a repair makes again are not deleted ones', () async {
    b.account('Wallet', {'PLN': 10000});
    final old = b.account('Old', {'PLN': 0});
    final food = b.category('Food');
    final older = b.build();
    await met(
      older,
      later(older, (e) {
        e.accounts.removeWhere((a) => a.id == old);
        e.categories.clear();
      }),
    );
    ok(await act(devices.phone, 'remove_moved_rows'));
    final store = devices.phone.store;
    ok(
      await store.putRecord(
        Fixtures.record(
          store,
          accountId: ExportBuilder.local(old),
          categoryId: ExportBuilder.local(food),
        ),
      ),
    );
    for (final code in ['recreate_account', 'recreate_category']) {
      final repair = [
        for (final issue in ok(devices.phone.integrity().evaluate())) ...issue.actions,
      ].firstWhere((a) => a.code == code);
      ok(await repair.run('Again'));
    }
    expect(ok(store.accounts.list()).map((a) => a.name), contains('Again'));
    expect(ok(store.categories.list()).single.title, 'Again');
    expect(issueOn(devices.phone), isNull);
  });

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

    test('says so when a copy\'s amount was changed, and names those copies first', () async {
      final [plain, changed] = [1, 2]
          .map(
            (n) => b.imported(
              wallet,
              'PLN',
              -100 * n,
              category: food,
              fingerprint: 'v1:${'b' * 64}',
              occurrence: n,
            ),
          )
          .toList();
      older = b.build();
      newer = later(older, (e) {
        e.recordImportKeys.clear();
        for (final r in e.records) {
          r.accountId = other;
        }
        for (final a in e.accounts) {
          a.balances.single.amountMinor = Int64(a.id == wallet ? 10000 : -1300);
        }
      });
      await met(older, newer);
      expect(twiceOn(devices.phone)!.facts, isNot(contains('amounts_differ')));
      final copies = ok(devices.laptop.store.records.list())
          .where((r) => r.posting.accountId == ExportBuilder.local(wallet))
          .toList();
      for (final amount in [-200, -1000]) {
        final copy = copies.singleWhere((r) => r.posting.amountMinor == Int64(amount));
        final edited = copy.deepCopy()..posting.amountMinor = Int64(amount - 5);
        ok(await devices.laptop.store.putRecord(edited));
      }
      await devices.sync();
      for (final device in devices.all) {
        final facts = twiceOn(device)!.facts;
        expect((facts['count'], facts['amounts_differ']), ('3', '2'));
        expect(facts['twins']!.split(',').last, ExportBuilder.local(plain.id));
        expect(facts['twins'], contains(ExportBuilder.local(changed.id)));
        final sample = facts['sample']!.split(',');
        expect(ok(device.store.records.get(sample.last)).posting.amountMinor, Int64(-100));
      }
    });

    test('and imported again there is not: the newest export has both', () async {
      final again = newer.deepCopy();
      final second = row.deepCopy()..id = b.id();
      again.records.add(second);
      again.recordImportKeys.add(older.recordImportKeys.single.deepCopy()..recordId = second.id);
      again.accounts.singleWhere((a) => a.id == wallet).balances.single.amountMinor = Int64(9000);
      await met(older, again);
      for (final device in devices.all) {
        expect(await balance(device, wallet), 9000);
        expect(await balance(device, other), -1000);
        expect(ok(device.integrity().evaluate()), isEmpty, reason: device.name);
      }
    });

    test('is asked about by neither issue while one of its forms is in conflict', () async {
      await met(older, newer);
      for (final device in devices.both) {
        final form = ok(device.store.records.list())
            .singleWhere((r) => r.posting.accountId == ExportBuilder.local(wallet));
        ok(await device.store.putRecord(form.deepCopy()..note = device.name));
      }
      await devices.sync();
      for (final device in devices.all) {
        expect(conflicts(device), 1);
        expect(twiceOn(device), isNull, reason: device.name);
        expect(issueOn(device), isNull, reason: device.name);
      }
    });

    test('moved, imported again and moved on two devices offline is two records, not three; '
        'both are known for what they were', () async {
      await moveIn(devices.laptop, older);
      Future<void> exchange() async {
        for (var i = 0; i < 2; i++) {
          await devices.laptop.syncNow();
          await devices.phone.syncNow();
        }
      }

      await exchange();
      final first = ok(devices.laptop.store.records.list()).single;
      await moveToOther(devices.laptop);
      // As the import's commit writes it (`import_two_devices_test`): the same key, so the same id.
      ok(
        await devices.laptop.store.putRecord(
          devices.laptop.store.madeHere(first.deepCopy()..rekeyedBefore = Int64(1)),
        ),
      );
      await exchange();
      await moveToOther(devices.laptop);
      await moveToOther(devices.phone);
      await exchange();
      for (final device in devices.both) {
        expect(await balance(device, wallet), 10000);
        expect(await balance(device, other), -2000, reason: device.name);
        expect(conflicts(device), 0);
      }
      final edited = ok(devices.laptop.store.records.list()).first;
      ok(
        await Ledger(devices.laptop.store).updateRecord(
          edited.id,
          wire.UpdateRecordRequest(
            title: 'Rolls',
            amountMinor: Int64(-1000),
            currency: 'PLN',
            date: '2026-10-01',
            accountId: ExportBuilder.local(other),
            categoryId: ExportBuilder.local(food),
          ),
        ),
      );
      await moveIn(
        devices.tablet!,
        later(older, (e) {
          drop(e, row.id);
          e.recordImportKeys.clear();
        }),
      );
      await devices.sync();
      for (final device in devices.all) {
        expect(issueOn(device)!.facts['records'], '2', reason: device.name);
      }
    });

    /// The row moved to Other on [device], and its original back beside it, as a statement imported
    /// again brings it: `record.moved_and_kept` (ADR-199) names both.
    Future<Record> movedAndBack(Device device) async {
      final original = ok(device.store.records.list())
          .singleWhere((r) => r.posting.accountId == ExportBuilder.local(wallet));
      await moveToOther(device);
      return ok(await device.store.putRecord(original.deepCopy()));
    }

    IntegrityAction deleteOne(Device device) => ok(device.integrity().evaluate())
        .singleWhere((i) => i.code == 'record.moved_and_kept')
        .actions
        .single;

    test('and here beside its moved form is answered for by both checks, one after the other', () async {
      await met(older, newer);
      final original = await movedAndBack(devices.laptop);
      expect(twiceOn(devices.laptop), isNotNull);
      ok(await deleteOne(devices.laptop).run(original.id));
      await removedOnce(devices.laptop);
      await devices.sync();
      for (final device in devices.all) {
        expect(await balance(device, other), -1000, reason: device.name);
        expect(conflicts(device), 0, reason: device.name);
      }
    });

    test('and here beside its moved form, answered by each check on another device, is not lost', () async {
      await met(older, newer);
      final original = await movedAndBack(devices.laptop);
      await devices.sync();
      final moved = deleteOne(devices.laptop).choices!.singleWhere((id) => id != original.id);
      // The laptop keeps the original of the two; the phone removes it as a copy of the server's.
      ok(await deleteOne(devices.laptop).run(moved));
      ok(await twiceOn(devices.phone)!.actions.single.run());
      await devices.sync();
      for (final device in devices.all) {
        expect(ok(device.store.records.conflicts()).map((c) => c.id), [original.id]);
      }
    });

    /// Moved to Other on the laptop, moved there on the server too, and its statement imported again on
    /// the server: the laptop's moved form, the server's, and a conflict on the original.
    Future<ZenConflict<Record>> movedOnBothAndImportedAgain() async {
      final again = newer.deepCopy();
      final second = row.deepCopy()..id = b.id();
      again.records.add(second);
      again.recordImportKeys.add(older.recordImportKeys.single.deepCopy()..recordId = second.id);
      again.accounts.singleWhere((a) => a.id == wallet).balances.single.amountMinor = Int64(9000);
      await moveIn(devices.laptop, older);
      await moveToOther(devices.laptop);
      await moveIn(devices.phone, again);
      await devices.sync();
      for (final device in devices.all) {
        expect(ok(device.integrity().evaluate()), isEmpty, reason: device.name);
        expect(await balance(device, other), -2000, reason: device.name);
      }
      final conflict = ok(devices.phone.store.records.conflicts()).single;
      expect(conflict.isDeleteConflict, isTrue);
      return conflict;
    }

    test('moved on a device and on the server, and imported again there, is asked about once the '
        'original is kept', () async {
      final conflict = await movedOnBothAndImportedAgain();
      final kept = conflict.sides.singleWhere((s) => !s.isDelete).value;
      ok(await devices.phone.store.records.resolve(conflict.id, kept));
      await devices.sync();
      final choices = deleteOne(devices.laptop).choices!;
      expect(choices, hasLength(2));
      expect(choices, contains(conflict.id));
      // The laptop's own moved form is the one too many: without it the store is as the server is.
      final made = choices.singleWhere((id) => id != conflict.id);
      ok(await deleteOne(devices.laptop).run(made));
      await devices.sync();
      for (final device in devices.all) {
        expect(await balance(device, wallet), 9000, reason: device.name);
        expect(await balance(device, other), -1000, reason: device.name);
        expect(ok(device.integrity().evaluate()), isEmpty, reason: device.name);
      }
    });

    // The limit ADR-199 names: nothing joins the laptop's moved form to the server's.
    for (final byIssue in [false, true]) {
      test('and is silent, though it counts twice, when the original is deleted by '
          '${byIssue ? 'the issue' : 'its conflict'}', () async {
        final conflict = await movedOnBothAndImportedAgain();
        final kept = conflict.sides.singleWhere((s) => !s.isDelete).value;
        ok(await devices.phone.store.records.resolve(conflict.id, byIssue ? kept : null));
        if (byIssue) ok(await deleteOne(devices.phone).run(conflict.id));
        await devices.sync();
        for (final device in devices.all) {
          expect(await balance(device, wallet), 10000, reason: device.name);
          expect(await balance(device, other), -2000, reason: device.name);
          expect(ok(device.integrity().evaluate()), isEmpty, reason: device.name);
        }
      });
    }

    test('deleted on the server but here beside its moved form is asked about by both', () async {
      await met(older, later(older, (e) {
        drop(e, row.id);
        e.recordImportKeys.clear();
      }));
      final original = await movedAndBack(devices.laptop);
      expect(issueOn(devices.laptop), isNotNull);
      ok(await deleteOne(devices.laptop).run(original.id));
      ok(await act(devices.laptop, 'remove_moved_rows'));
      expect(ok(devices.laptop.store.records.list()), isEmpty);
      expect(ok(devices.laptop.integrity().evaluate()), isEmpty);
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
