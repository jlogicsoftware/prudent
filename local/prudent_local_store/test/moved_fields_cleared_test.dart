// Two devices that each move in an export of one account, where the server cleared a FIELD between
// the two exports. The newer export holds the field at its proto3 default, which the store keeps as
// unset; the other device's older value must not come back without anyone being asked.
import 'package:fixnum/fixnum.dart';
import 'package:prudent_local_store/prudent_local_store.dart';
import 'package:prudent_proto/generated/prudent/v1/categories.pb.dart' as wire_c;
import 'package:prudent_proto/generated/prudent/v1/plans.pb.dart' as wire_p;
import 'package:prudent_proto/generated/prudent/v1/privacy.pb.dart' as wire;
import 'package:protobuf/protobuf.dart';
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

Future<void> moveIn(Device device, wire.DataExport export) async =>
    expect(await MoveIn(device.store).run(export), isA<MovedIn>(), reason: device.name);

/// The fields in conflict on this device, by collection.
Map<String, Set<String>> conflicts(PrudentLocalStore store) {
  Set<String> of<T extends GeneratedMessage>(ZenCollection<T> collection, T type) => {
    for (final conflict in ok(collection.conflicts()))
      for (final tag in conflict.fields) type.info_.fieldInfo[tag]!.name,
  };
  return {
    'accounts': of(store.accounts, Account()),
    'account_currencies': of(store.accountCurrencies, AccountCurrency()),
    'categories': of(store.categories, Category()),
    'records': of(store.records, Record()),
    'transfers': of(store.transfers, Transfer()),
    'plans': of(store.plans, Plan()),
    'occurrences': of(store.occurrences, OccurrenceState()),
    'budgets': of(store.budgets, Budget()),
    'budget_resets': of(store.budgetResets, BudgetCarryOverReset()),
    'goals': of(store.goals, Goal()),
    'goal_allocations': of(store.goalAllocations, GoalAllocation()),
    'settings': of(store.settings, Settings()),
    'moved_rows': of(store.movedRows, MovedRows()),
  }..removeWhere((_, fields) => fields.isEmpty);
}

/// An export in which every field the server can clear has a value.
wire.DataExport everyFieldSet(ExportBuilder b) {
  final wallet = b.account(
    'Wallet',
    {'PLN': 10000, 'EUR': 500},
    isDefault: true,
    eligibleForGoals: true,
    accountNumber: '12345678901234567890123456',
  );
  final food = b.category('Food', kind: wire_c.CategoryKind.CATEGORY_KIND_EXPENSE, archived: true);
  b.record(wallet, 'PLN', -1000, category: food)
    ..payee = 'Synthetic payee'
    ..note = 'Synthetic note';
  final plan = b.plan(wallet, 'PLN', -5000, food, '2026-10-01');
  b.occurrenceRead(
    b.occurrence(plan, '2026-10-01', wire_p.OccurrenceStatus.OCCURRENCE_STATUS_SKIPPED),
    1790000000000,
  );
  b.goal('Trip', 'PLN', 100000, targetDate: '2027-06-01');
  final export = b.build();
  export.categories.single
    ..description = 'Synthetic description'
    ..colorArgb = 0xFF336699;
  export.plans.single
    ..payee = 'Synthetic landlord'
    ..note = 'Synthetic note'
    ..reminder = wire_p.Reminder(enabled: true, leadDays: 3);
  return export;
}

/// Every field a move states: its collection, its name, and the server's change that clears it.
final List<(String, String, void Function(wire.DataExport e))> cleared = [
  ('accounts', 'active', (e) => e.accounts.single.isActive = false),
  ('accounts', 'includeInTotal', (e) => e.accounts.single.includeInTotal = false),
  ('accounts', 'includeInOverview', (e) => e.accounts.single.includeInOverview = false),
  ('accounts', 'eligibleForGoals', (e) => e.accounts.single.eligibleForGoals = false),
  ('accounts', 'accountNumber', (e) => e.accounts.single.clearAccountNumber()),
  // PLN opened at 100.00 and has a record of -10.00, so a balance of -10.00 is an opening of 0.
  (
    'account_currencies',
    'openingMinor',
    (e) => e.accounts.single.balances.first.amountMinor = Int64(-1000),
  ),
  ('categories', 'description', (e) => e.categories.single.description = ''),
  ('categories', 'colorArgb', (e) => e.categories.single.colorArgb = 0),
  ('categories', 'archived', (e) => e.categories.single.archived = false),
  (
    'categories',
    'kind',
    (e) => e.categories.single.kind = wire_c.CategoryKind.CATEGORY_KIND_UNSPECIFIED,
  ),
  ('records', 'categoryId', (e) => e.records.single.clearCategoryId()),
  ('records', 'payee', (e) => e.records.single.clearPayee()),
  ('records', 'note', (e) => e.records.single.clearNote()),
  ('plans', 'payee', (e) => e.plans.single.clearPayee()),
  ('plans', 'note', (e) => e.plans.single.clearNote()),
  // As the server writes a reminder that is off: never absent. The move leaves its defaults unset.
  (
    'plans',
    'reminder',
    (e) => e.plans.single.reminder = wire_p.Reminder(enabled: false, leadDays: 1),
  ),
  // The skip restored: the row stays for its read mark (ADR-164).
  (
    'occurrences',
    'skipped',
    (e) => e.occurrences.single.status = wire_p.OccurrenceStatus.OCCURRENCE_STATUS_PLANNED,
  ),
  ('occurrences', 'reminderReadAtMs', (e) => e.occurrenceReads.clear()),
  ('goals', 'targetDate', (e) => e.goals.single.clearTargetDate()),
  ('settings', 'defaultAccountId', (e) => e.accounts.single.isDefault = false),
];

void main() {
  late TwoDevices devices;
  late ExportBuilder b;
  setUp(() async {
    devices = await TwoDevices.create();
    b = ExportBuilder();
  });
  tearDown(() => devices.dispose());

  // Every field a move states (StorePolicies.clearedByServer), set in the older export and cleared in
  // the newer. The last test of this file fails when a stated field has no case here.
  for (final (collection, field, clear) in cleared) {
    for (final laptopHasOlder in [true, false]) {
      final order = laptopHasOlder ? 'older on the laptop' : 'older on the phone';
      test('$collection.$field cleared between two exports is a question ($order)', () async {
        final older = everyFieldSet(b);
        final newer = later(older, clear);
        await moveIn(devices.laptop, laptopHasOlder ? older : newer);
        await moveIn(devices.phone, laptopHasOlder ? newer : older);
        await devices.sync();
        for (final device in devices.both) {
          expect(conflicts(device.store), {
            collection: {field},
          }, reason: device.name);
        }
      });
    }
  }

  test('an opening amount set to 0 leaves the balance unsettled until someone answers', () async {
    final wallet = b.account('Wallet', {'PLN': 10000});
    b.record(wallet, 'PLN', -1000);
    final older = b.build();
    await moveIn(devices.laptop, older);
    await moveIn(
      devices.phone,
      later(older, (e) => e.accounts.single.balances.single.amountMinor = Int64(-1000)),
    );
    await devices.sync();
    for (final device in devices.both) {
      expect(ok(await Ledger(device.store).listAccounts()).unsettled, isNotEmpty);
    }

    final conflict = ok(devices.laptop.store.accountCurrencies.conflicts()).single;
    ok(
      await devices.laptop.store.accountCurrencies.resolve(
        conflict.id,
        conflict.sides.firstWhere((side) => side.value?.openingMinor == Int64.ZERO).value,
      ),
    );
    await devices.sync();
    for (final device in devices.both) {
      final accounts = ok(await Ledger(device.store).listAccounts());
      expect(accounts.unsettled, isEmpty, reason: device.name);
      expect(
        accounts.value.accounts.single.balances.single.amountMinor,
        Int64(-1000),
        reason: device.name,
      );
    }
  });

  // The flags shown are the later device's, so a total that read them would be decided by a clock.
  for (final laptopFirst in [true, false]) {
    for (final (name, clear) in <(String, void Function(wire.DataExport))>[
      ('taken out of the total', (e) => e.accounts.last.includeInTotal = false),
      ('made inactive', (e) => e.accounts.last.isActive = false),
    ]) {
      test('an account $name is named as left out of the total '
          '(${laptopFirst ? 'older export first' : 'newer export first'})', () async {
        b.account('Wallet', {'PLN': 10000});
        final savings = b.account('Savings', {'PLN': 500000});
        final older = b.build();
        final newer = later(older, clear);
        if (laptopFirst) await moveIn(devices.laptop, older);
        await moveIn(devices.phone, newer);
        if (!laptopFirst) await moveIn(devices.laptop, older);
        await devices.sync();
        for (final device in devices.both) {
          final accounts = ok(await Ledger(device.store).listAccounts());
          expect(accounts.disputedInTotal, {ExportBuilder.local(savings)}, reason: device.name);
          expect(accounts.unsettled, isEmpty, reason: 'its own balance is settled');
          expect(accounts.isSettled, isFalse);
        }
      });
    }
  }

  test('an account outside the total either way is not named', () async {
    b.account('Savings', {'PLN': 500000});
    final older = b.build()..accounts.single.includeInTotal = false;
    await moveIn(devices.laptop, older);
    await moveIn(devices.phone, later(older, (e) => e.accounts.single.isActive = false));
    await devices.sync();
    expect(conflicts(devices.phone.store), {
      'accounts': {'active'},
    });
    expect(ok(await Ledger(devices.phone.store).listAccounts()).disputedInTotal, isEmpty);
  });

  void flags(wire.DataExport export, {required bool active, required bool inTotal}) =>
      export.accounts.single
        ..isActive = active
        ..includeInTotal = inTotal;

  // The account shown is put together field by field, so it can match no side of the conflict.
  test('an account shown as counted though no side counts it is named', () async {
    final savings = b.account('Savings', {'PLN': 500000});
    final older = b.build();
    flags(older, active: true, inTotal: false);
    await moveIn(devices.laptop, older);
    await moveIn(devices.phone, later(older, (e) => flags(e, active: false, inTotal: true)));
    final id = ExportBuilder.local(savings);
    for (final active in [false, true]) {
      final account = ok(devices.laptop.store.accounts.get(id));
      ok(await devices.laptop.store.putAccount(account.deepCopy()..active = active));
    }
    await devices.sync();
    for (final device in devices.both) {
      final shown = ok(device.store.accounts.get(id));
      expect((shown.active, shown.includeInTotal), (true, true));
      expect(ok(await Ledger(device.store).listAccounts()).disputedInTotal, {id});
    }
  });

  // Two devices' equal answers merge under one author, so no side holds the laptop's own answer.
  test('an account one of three devices counts is named though no side counts it', () async {
    final three = await TwoDevices.create(withTablet: true);
    addTearDown(three.dispose);
    final savings = b.account('Savings', {'PLN': 500000});
    final first = b.build();
    final second = later(first, (e) => flags(e, active: false, inTotal: true));
    final third = later(second, (e) => flags(e, active: false, inTotal: false));
    await moveIn(three.laptop, first);
    await moveIn(three.phone, second);
    await moveIn(three.tablet!, third);
    await three.sync();
    for (final device in three.all) {
      expect(ok(await Ledger(device.store).listAccounts()).disputedInTotal, {
        ExportBuilder.local(savings),
      }, reason: device.name);
    }
  });

  test('a reminder that is off is spelled as the ledger spells it', () async {
    final plan = b.plan(
      b.account('Wallet', {'PLN': 10000}),
      'PLN',
      -5000,
      b.category('Rent'),
      '2026-10-01',
    );
    final server = b.build()..plans.single.reminder = wire_p.Reminder(enabled: false, leadDays: 1);
    // A copy from a device where the plan was edited, which leaves the default out.
    final copy = server.deepCopy()
      ..clearProfile()
      ..plans.single.clearReminder();
    await moveIn(devices.laptop, server);
    await moveIn(devices.phone, copy);
    await devices.sync();
    expect(conflicts(devices.phone.store), isEmpty);
    expect(ok(devices.phone.store.plans.list()).single.id, ExportBuilder.local(plan));
  });

  test('a payment is not deleted for a skip that is itself disputed', () async {
    final wallet = b.account('Wallet', {'PLN': 10000});
    final plan = b.plan(wallet, 'PLN', -5000, b.category('Rent'), '2026-10-01');
    final occurrence = b.occurrence(
      plan,
      '2026-10-01',
      wire_p.OccurrenceStatus.OCCURRENCE_STATUS_SKIPPED,
    );
    b.occurrenceRead(occurrence, 1790000000000);
    final older = b.build();
    occurrence.status = wire_p.OccurrenceStatus.OCCURRENCE_STATUS_COMPLETED;
    b.confirmation(occurrence);
    final newer = b.build()..exportedAtMs = older.exportedAtMs + 86400000;
    // The older export is moved in last, so its skip is the one shown and the issue is listed.
    await moveIn(devices.phone, newer);
    await Future<void>.delayed(const Duration(milliseconds: 5));
    await moveIn(devices.laptop, older);
    await devices.sync();
    expect(conflicts(devices.phone.store)['occurrences'], {'skipped'});
    final issue = ok(devices.phone.integrity().evaluate())
        .singleWhere((i) => i.code == 'occurrence.skipped_and_paid');
    for (final action in issue.actions) {
      final refused = await (action as dynamic).run() as ZenResult<Object?>;
      expect(refused.errorOrNull?.internalData?['code'], IntegrityRefusals.paymentUnsettled);
    }
    expect(ok(devices.phone.store.records.list()), hasLength(1));
  });

  test('one export with every such field empty is no question on either device', () async {
    final export = everyFieldSet(b);
    for (final (_, _, clear) in cleared) {
      clear(export);
    }
    await moveIn(devices.laptop, export);
    await moveIn(devices.phone, export);
    await devices.sync();
    for (final device in devices.both) {
      expect(conflicts(device.store), isEmpty, reason: device.name);
    }
  });

  // The cost of the decision, kept visible: an empty field is a fact on both devices, so giving it a
  // value on one of them before their first sync is a disagreement too.
  test('a field empty in the older export and set in the newer is asked about too', () async {
    final wallet = b.account('Wallet', {'PLN': 10000});
    b.record(wallet, 'PLN', -1000);
    final older = b.build();
    await moveIn(devices.laptop, older);
    await moveIn(devices.phone, later(older, (e) => e.records.single.note = 'Synthetic note'));
    await devices.sync();
    expect(conflicts(devices.phone.store), {
      'records': {'note'},
    });
  });

  test('once the devices have synced, filling an empty field is no question', () async {
    final wallet = b.account('Wallet', {'PLN': 10000});
    b.record(wallet, 'PLN', -1000);
    final export = b.build();
    await moveIn(devices.laptop, export);
    await moveIn(devices.phone, export);
    await devices.sync();
    final record = ok(devices.laptop.store.records.list()).single;
    ok(await devices.laptop.store.putRecord(record.deepCopy()..note = 'Synthetic note'));
    await devices.sync();
    expect(conflicts(devices.phone.store), isEmpty);
    expect(ok(devices.phone.store.records.list()).single.note, 'Synthetic note');
  });

  // Its empty fields never saw the edits, as the fields it holds a value for never did.
  test(
    'a device that moves the export in and joins later asks about fields filled since',
    () async {
      final three = await TwoDevices.create(withTablet: true);
      addTearDown(three.dispose);
      b.record(b.account('Wallet', {'PLN': 10000}), 'PLN', -1000);
      final export = b.build();
      await moveIn(three.laptop, export);
      await moveIn(three.phone, export);
      await three.laptop.syncNow();
      await three.phone.syncNow();
      final record = ok(three.phone.store.records.list()).single;
      ok(await three.phone.store.putRecord(record.deepCopy()..note = 'Synthetic note'));
      await three.phone.syncNow();
      await moveIn(three.tablet!, export);
      await three.sync();
      for (final device in three.all) {
        expect(conflicts(device.store), {
          'records': {'note'},
        }, reason: device.name);
      }
    },
  );

  test('one export moved in on both devices is no question', () async {
    final wallet = b.account('Wallet', {'PLN': 0, 'EUR': 500});
    b.record(wallet, 'PLN', -1000);
    final export = b.build();
    await moveIn(devices.laptop, export);
    await moveIn(devices.phone, export);
    await devices.sync();
    for (final device in devices.both) {
      expect(ok(device.store.records.conflicts()), isEmpty);
      expect(ok(device.store.accounts.conflicts()), isEmpty);
      expect(ok(device.store.accountCurrencies.conflicts()), isEmpty);
      expect(ok(device.integrity().evaluate()), isEmpty);
    }
  });

  test('a changed (not cleared) note is already a question today', () async {
    final wallet = b.account('Wallet', {'PLN': 10000});
    b.record(wallet, 'PLN', -1000).note = 'Synthetic note';
    final older = b.build();
    await moveIn(devices.laptop, older);
    await moveIn(devices.phone, later(older, (e) => e.records.single.note = 'Another note'));
    await devices.sync();
    expect(conflicts(devices.phone.store), {
      'records': {'note'},
    });
  });

  test('every field of a moved row is stated, or named here with why it is not', () {
    const derived = 'part of the id';
    const never = 'the server never clears it';
    const device = 'only a device writes it, an export says nothing about it';
    final notStated = <GeneratedMessage, (String, Map<String, String>)>{
      Account(): (
        'accounts',
        {
          'name': never,
          'kind': never,
          'clearedAccountNumber': device,
          'clearedWhileHeldBy': device,
          'keptAsOfMs': device,
        },
      ),
      AccountCurrency(): (
        'account_currencies',
        {
          'accountId': derived,
          'currency': derived,
          'position': 'display order, no figure reads it',
          'keptAsOfMs': device,
        },
      ),
      Category(): ('categories', {'title': never, 'iconKey': never, 'keptAsOfMs': device}),
      Record(): (
        'records',
        {
          'title': never,
          'posting': never,
          'date': never,
          'correction': never,
          'planLink': derived,
          'importKey': derived,
          'keptByRepairs': device,
          'keptAsOfMs': device,
          'rekeyedFrom': device,
          'rekeyedBefore': device,
        },
      ),
      Transfer(): (
        'transfers',
        {
          'title': never,
          'date': never,
          'source': never,
          'destination': never,
          'keptAsOfMs': device,
        },
      ),
      Budget(): (
        'budgets',
        {
          'categoryId': derived,
          'month': derived,
          'currency': derived,
          'amountMinor': never,
          'keptAsOfMs': device,
        },
      ),
      BudgetCarryOverReset(): (
        'budget_resets',
        {
          'categoryId': never,
          'month': never,
          'currency': never,
          'discardedMinor': never,
          'note': never,
          'createdBy': never,
          'createdAtMs': never,
          'revocation': never,
        },
      ),
      Goal(): (
        'goals',
        {
          'name': never,
          'currency': never,
          'targetAmountMinor': never,
          'status': never,
          'statusChangedAtMs': never,
          'createdAtMs': never,
        },
      ),
      GoalAllocation(): (
        'goal_allocations',
        {
          'kind': never,
          'sourceGoalId': never,
          'targetGoalId': never,
          'currency': never,
          'amountMinor': never,
          'note': never,
          'createdAtMs': never,
          'createdBy': never,
          'compensates': device,
          'recordedOrder': device,
        },
      ),
      Plan(): (
        'plans',
        {
          'title': never,
          'posting': never,
          'categoryId': never,
          'schedule': never,
          'keptAsOfMs': device,
        },
      ),
      OccurrenceState(): (
        'occurrences',
        {'planId': derived, 'occurrenceDate': derived, 'keptAsOfMs': device},
      ),
      Settings(): ('settings', {'mainCurrency': never}),
    };
    final stated = StorePolicies.clearedByServer;
    for (final MapEntry(key: message, value: (collection, reasons)) in notStated.entries) {
      final fields = {for (final f in message.info_.fieldInfo.values) f.name}..remove('id');
      final written = {
        for (final tag in stated[collection] ?? const <int>{}) message.info_.fieldInfo[tag]!.name,
      };
      expect(written.intersection(reasons.keys.toSet()), isEmpty, reason: collection);
      expect(written.union(reasons.keys.toSet()), fields, reason: collection);
      expect(
        {
          for (final (c, field, _) in cleared)
            if (c == collection) field,
        },
        written,
        reason: 'a case above for each stated field of $collection',
      );
    }
    expect({for (final (c, _) in notStated.values) c}.containsAll(stated.keys), isTrue);
  });
}
