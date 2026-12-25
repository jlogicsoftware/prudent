// Unit 6a's two-device cases: budgets, resets, goals and envelopes on two real sessions — two
// encrypted stores synced through jZen's ZenFolderCloud. Nothing is mocked.
//
// What is proven: a figure never reads a value two devices disagree about — a disputed record,
// budget, account flag or goal target counts in no budget summary, free money or progress, and the
// answer names it — and a rule that refuses a change reads every side of a conflict; envelope entries
// made offline on both devices are all kept; and what a merge breaks across records — an envelope
// below zero, money in a goal archived meanwhile, two live resets for one slot — is listed on both
// devices and settled by one action, never by editing the history.
import 'package:fixnum/fixnum.dart';
import 'package:prudent_local_store/prudent_local_store.dart';
import 'package:prudent_proto/generated/prudent/v1/accounts.pb.dart' as wire;
import 'package:prudent_proto/generated/prudent/v1/budgets.pb.dart' as wire;
import 'package:prudent_proto/generated/prudent/v1/categories.pb.dart' as wire;
import 'package:prudent_proto/generated/prudent/v1/goal_allocations.pb.dart' as wire;
import 'package:prudent_proto/generated/prudent/v1/goals.pb.dart' as wire;
import 'package:prudent_proto/generated/prudent/v1/records.pb.dart' as wire;
import 'package:test/test.dart';
import 'package:zen_core/zen_core.dart';
import 'package:zen_store/zen_store.dart' show ZenIncomingRecord;

import 'support/two_devices.dart';

void main() {
  late TwoDevices devices;
  late Ledger laptop;
  late Ledger phone;
  var clock = 1000;
  int tick() => clock += 10;

  setUp(() async {
    devices = await TwoDevices.create();
    laptop = Ledger(devices.laptop.store, clock: tick);
    phone = Ledger(devices.phone.store, clock: tick);
  });
  tearDown(() async => devices.dispose());

  List<Ledger> both() => [laptop, phone];

  int statusOf(ZenResult<Object?> result) => switch (result) {
    ZenFailure(:final error) => LedgerErrors.statusOf(error) ?? -1,
    ZenSuccess() => 200,
  };

  /// An eligible PLN account holding 100.00 and an expense category, made on the laptop and synced.
  Future<({String account, String category})> setUpLedger() async {
    final account = Device.ok(
      await laptop.createAccount(
        wire.CreateAccountRequest(
          name: 'Wallet',
          type: wire.AccountType.ACCOUNT_TYPE_CASH,
          isActive: true,
          eligibleForGoals: true,
          balances: [wire.CurrencyBalance(currency: 'PLN', amountMinor: Int64(10000))],
        ),
      ),
    ).value;
    final category = Device.ok(
      await laptop.createCategory(
        wire.CreateCategoryRequest(
          title: 'Food',
          iconKey: 'food',
          kind: wire.CategoryKind.CATEGORY_KIND_EXPENSE,
        ),
      ),
    );
    await devices.sync();
    return (account: account.id, category: category.id);
  }

  Future<wire.Record> spend(
    Ledger on,
    ({String account, String category}) l,
    int amount, {
    String date = '2026-11-02',
  }) async => Device.ok(
    await on.createRecord(
      wire.CreateRecordRequest(
        title: 'Bread',
        amountMinor: Int64(amount),
        date: date,
        categoryId: l.category,
        accountId: l.account,
        currency: 'PLN',
      ),
    ),
  );

  Future<String> goal(Ledger on, {int target = 5000}) async => Device.ok(
    await on.createGoal(
      wire.CreateGoalRequest(name: 'Bike', currency: 'PLN', targetAmountMinor: Int64(target)),
    ),
  ).id;

  Future<ZenResult<wire.GoalAllocation>> entry(
    Ledger on,
    wire.GoalAllocationKind kind,
    int amount, {
    String? source,
    String? target,
  }) => on.createGoalAllocation(
    wire.CreateGoalAllocationRequest(
      kind: kind,
      amountMinor: Int64(amount),
      sourceGoalId: source,
      targetGoalId: target,
    ),
  );

  const allocate = wire.GoalAllocationKind.GOAL_ALLOCATION_KIND_ALLOCATE;
  const withdraw = wire.GoalAllocationKind.GOAL_ALLOCATION_KIND_WITHDRAW;

  group('budget figures', () {
    test('a disputed amount counts in no budget figure on either device, and is named', () async {
      final l = await setUpLedger();
      Device.ok(await laptop.setBudget(l.category, '2026-11', 'PLN', 5000));
      final record = await spend(laptop, l, -1000);
      await devices.sync();
      Device.ok(
        await laptop.updateRecord(
          record.id,
          wire.UpdateRecordRequest(
            title: 'Bread',
            amountMinor: Int64(-1500),
            date: '2026-11-02',
            categoryId: l.category,
            accountId: l.account,
            currency: 'PLN',
          ),
        ),
      );
      Device.ok(
        await phone.updateRecord(
          record.id,
          wire.UpdateRecordRequest(
            title: 'Bread',
            amountMinor: Int64(-2500),
            date: '2026-11-02',
            categoryId: l.category,
            accountId: l.account,
            currency: 'PLN',
          ),
        ),
      );
      await devices.sync();
      for (final ledger in both()) {
        final summary = Device.ok(await ledger.budgetSummary('2026-11', 'PLN'));
        expect(summary.value.items.single.actualMinor, Int64.ZERO);
        expect(summary.value.items.single.remainingMinor, Int64(5000));
        expect(summary.unsettled, {
          l.category: [record.id],
        });
        // The carry-over into the next month leaves it out too, and says so.
        Device.ok(await ledger.setBudget(l.category, '2026-12', 'PLN', 5000));
        final next = Device.ok(await ledger.budgetSummary('2026-12', 'PLN'));
        expect(next.value.items.single.carryOverMinor, Int64(5000));
        expect(next.unsettled[l.category], [record.id]);
      }
    });

    test('a record moved to another month on one device and deleted on the other', () async {
      final l = await setUpLedger();
      Device.ok(await laptop.setBudget(l.category, '2026-11', 'PLN', 5000));
      Device.ok(await laptop.setBudget(l.category, '2026-12', 'PLN', 5000));
      final record = await spend(laptop, l, -1000);
      await devices.sync();
      Device.ok(
        await laptop.updateRecord(
          record.id,
          wire.UpdateRecordRequest(
            title: 'Bread',
            amountMinor: Int64(-1000),
            date: '2026-12-01',
            categoryId: l.category,
            accountId: l.account,
            currency: 'PLN',
          ),
        ),
      );
      Device.ok(await phone.deleteRecord(record.id));
      await devices.sync();
      for (final ledger in both()) {
        // Neither side counts it in November any more: that month is settled without it.
        final november = Device.ok(await ledger.budgetSummary('2026-11', 'PLN'));
        expect(november.value.items.single.actualMinor, Int64.ZERO);
        expect(november.isSettled, isTrue);
        // December is where one side has it and the other has nothing: left out, and named.
        final december = Device.ok(await ledger.budgetSummary('2026-12', 'PLN'));
        expect(december.value.items.single.actualMinor, Int64.ZERO);
        expect(december.unsettled[l.category], [record.id]);
      }
    });

    test('two plans for one slot: the slot counts in no figure until settled', () async {
      final l = await setUpLedger();
      Device.ok(await laptop.setBudget(l.category, '2026-11', 'PLN', 5000));
      await devices.sync();
      Device.ok(await laptop.setBudget(l.category, '2026-11', 'PLN', 6000));
      Device.ok(await phone.setBudget(l.category, '2026-11', 'PLN', 7000));
      await devices.sync();
      final slot = DerivedIds.budget(l.category, '2026-11', 'PLN');
      for (final ledger in both()) {
        final summary = Device.ok(await ledger.budgetSummary('2026-11', 'PLN'));
        expect(summary.value.items, isEmpty);
        expect(summary.unsettled, {
          l.category: [slot],
        });
        // And the slot refuses a write until the person settles it (the store's own refusal).
        expect(await ledger.setBudget(l.category, '2026-11', 'PLN', 1), isA<ZenFailure<Object?>>());
      }
    });

    test('a reset is refused while the carry-over it would record leaves something out', () async {
      final l = await setUpLedger();
      Device.ok(await laptop.setBudget(l.category, '2026-10', 'PLN', 5000));
      await devices.sync();
      Device.ok(await laptop.setBudget(l.category, '2026-10', 'PLN', 6000));
      Device.ok(await phone.setBudget(l.category, '2026-10', 'PLN', 7000));
      await devices.sync();
      final result = await laptop.resetBudgetCarryOver(
        wire.ResetBudgetCarryOverRequest(categoryId: l.category, month: '2026-11', currency: 'PLN'),
      );
      expect(statusOf(result), 409);
      expect(Device.ok(devices.laptop.store.budgetResets.list()), isEmpty);
    });

    test('a dispute in the reset month itself does not block the reset: the carry-over into it '
        'cannot read it', () async {
      final l = await setUpLedger();
      Device.ok(await laptop.setBudget(l.category, '2026-10', 'PLN', 5000));
      final record = await spend(laptop, l, -1000, date: '2026-11-03');
      await devices.sync();
      wire.UpdateRecordRequest edit(int amount) => wire.UpdateRecordRequest(
        title: 'Bread',
        amountMinor: Int64(amount),
        date: '2026-11-03',
        categoryId: l.category,
        accountId: l.account,
        currency: 'PLN',
      );
      Device.ok(await laptop.updateRecord(record.id, edit(-2000)));
      Device.ok(await phone.updateRecord(record.id, edit(-3000)));
      await devices.sync();
      final reset = Device.ok(
        await laptop.resetBudgetCarryOver(
          wire.ResetBudgetCarryOverRequest(
            categoryId: l.category,
            month: '2026-11',
            currency: 'PLN',
          ),
        ),
      );
      expect(reset.discardedMinor, Int64(5000));
      // With November budgeted, a reset from December reads November's spending: refused.
      Device.ok(await laptop.setBudget(l.category, '2026-11', 'PLN', 5000));
      expect(
        statusOf(
          await laptop.resetBudgetCarryOver(
            wire.ResetBudgetCarryOverRequest(
              categoryId: l.category,
              month: '2026-12',
              currency: 'PLN',
            ),
          ),
        ),
        409,
      );
    });

    test('a category is still used by a budget only the other side of a conflict holds', () async {
      final l = await setUpLedger();
      Device.ok(await laptop.setBudget(l.category, '2026-11', 'PLN', 5000));
      await devices.sync();
      Device.ok(await laptop.deleteBudget(l.category, '2026-11', 'PLN'));
      Device.ok(await phone.setBudget(l.category, '2026-11', 'PLN', 6000));
      await devices.sync();
      for (final ledger in both()) {
        expect(statusOf(await ledger.deleteCategory(l.category)), 409);
      }
    });

    test('two resets of one slot made offline: one issue on both devices, revoke one', () async {
      final l = await setUpLedger();
      final request = wire.ResetBudgetCarryOverRequest(
        categoryId: l.category,
        month: '2026-11',
        currency: 'PLN',
      );
      final first = Device.ok(await laptop.resetBudgetCarryOver(request));
      final second = Device.ok(await phone.resetBudgetCarryOver(request));
      await devices.sync();
      for (final device in devices.both) {
        final issues = Device.ok(device.integrity().evaluate());
        expect(issues.map((i) => i.code), ['budget.reset_slot_twice']);
      }
      // Both resets are live: the slot refuses a third on either device.
      expect(statusOf(await phone.resetBudgetCarryOver(request)), 409);
      final issue = Device.ok(devices.phone.integrity().evaluate()).single;
      Device.ok(await issue.actions.single.run(second.id));
      await devices.sync();
      for (final device in devices.both) {
        expect(Device.ok(device.integrity().evaluate()), isEmpty);
      }
      final history = Device.ok(await laptop.listBudgetResets());
      expect(
        {for (final r in history.resets) r.id: r.revokedAtMs != Int64.ZERO},
        {first.id: false, second.id: true},
      );
    });
  });

  group('a repair offered before the other device settled the issue', () {
    test(
      'a reset picked after the other was taken back is refused: the last one stays live',
      () async {
        final l = await setUpLedger();
        final request = wire.ResetBudgetCarryOverRequest(
          categoryId: l.category,
          month: '2026-11',
          currency: 'PLN',
        );
        final first = Device.ok(await laptop.resetBudgetCarryOver(request));
        final second = Device.ok(await phone.resetBudgetCarryOver(request));
        await devices.sync();
        // The phone's page is open, offered both resets, while the laptop settles the issue.
        final stale = Device.ok(devices.phone.integrity().evaluate()).single;
        final settle = Device.ok(devices.laptop.integrity().evaluate()).single;
        Device.ok(await settle.actions.single.run(first.id));
        await devices.sync();

        final picked = await stale.actions.single.run(second.id);

        expect(picked.errorOrNull, isA<ZenConflictError>());
        expect(picked.errorOrNull?.internalData?['code'], IntegrityRefusals.groupGone);
        await devices.sync();
        for (final device in devices.both) {
          expect(Device.ok(device.integrity().evaluate()), isEmpty);
        }
        expect(
          {
            for (final r in Device.ok(await phone.listBudgetResets()).resets)
              r.id: r.revokedAtMs != Int64.ZERO,
          },
          {first.id: true, second.id: false},
        );
      },
    );
  });

  group('goals and envelopes', () {
    test('a deficit repaired on both devices is one entry: the envelope ends at exactly zero', () async {
      await setUpLedger();
      final bike = await goal(laptop);
      Device.ok(await entry(laptop, allocate, 1000, target: bike));
      await devices.sync();
      Device.ok(await entry(laptop, withdraw, 800, source: bike));
      Device.ok(await entry(phone, withdraw, 700, source: bike));
      await devices.sync();
      // Both people see the issue and both choose the repair, offline, before the other's arrives.
      for (final device in devices.both) {
        final issue = Device.ok(device.integrity().evaluate()).single;
        expect(issue.code, 'goal.envelope_below_zero');
        Device.ok(await issue.actions.single.run());
      }
      await devices.sync();
      for (final ledger in both()) {
        expect(
          Device.ok(await ledger.listGoalEnvelopes()).envelopes.single.amountMinor,
          Int64.ZERO,
        );
        expect(Device.ok(await ledger.listGoalAllocations()).allocations, hasLength(4));
      }
      for (final device in devices.both) {
        expect(Device.ok(device.store.goalAllocations.conflicts()), isEmpty);
        expect(Device.ok(device.integrity().evaluate()), isEmpty);
      }
    });

    test('money withdrawn from an archived goal on both devices is one entry', () async {
      await setUpLedger();
      final bike = await goal(laptop);
      await devices.sync();
      Device.ok(await laptop.archiveGoal(bike));
      Device.ok(await entry(phone, allocate, 1200, target: bike));
      await devices.sync();
      for (final device in devices.both) {
        final issue = Device.ok(device.integrity().evaluate()).single;
        expect(issue.code, 'goal.archived_holds_money');
        Device.ok(await issue.actions.singleWhere((a) => a.code == 'withdraw_all').run());
      }
      await devices.sync();
      for (final ledger in both()) {
        expect(
          Device.ok(await ledger.listGoalEnvelopes()).envelopes.single.amountMinor,
          Int64.ZERO,
        );
      }
      for (final device in devices.both) {
        expect(Device.ok(device.store.goalAllocations.conflicts()), isEmpty);
        expect(Device.ok(device.integrity().evaluate()), isEmpty);
      }
    });

    /// An entry written to [device]'s store directly, as a merge can leave one: the ledger refuses a
    /// withdrawal from a negative envelope and an allocation into an archived goal.
    Future<GoalAllocation> raw(
      Device device,
      AllocationKind kind,
      String goalId,
      int amount,
    ) async {
      final entry = GoalAllocation(
        id: device.store.newId(),
        kind: kind,
        currency: 'PLN',
        amountMinor: Int64(amount),
        createdAtMs: Int64(tick()),
      );
      if (kind == AllocationKind.ALLOCATION_KIND_ALLOCATE) {
        entry.targetGoalId = goalId;
      } else {
        entry.sourceGoalId = goalId;
      }
      return Device.ok(await device.store.addGoalAllocation(entry));
    }

    test('deficits repaired on two devices that read different entries: the overshoot is named and '
        'undone once', () async {
      await setUpLedger();
      final bike = await goal(laptop);
      Device.ok(await entry(laptop, allocate, 1000, target: bike));
      await devices.sync();
      Device.ok(await entry(laptop, withdraw, 800, source: bike));
      Device.ok(await entry(phone, withdraw, 700, source: bike));
      await devices.sync();
      // The laptop takes 100 more before the phone has it: it reads -600, the phone -500.
      await raw(devices.laptop, AllocationKind.ALLOCATION_KIND_WITHDRAW, bike, 100);
      for (final device in devices.both) {
        Device.ok(await Device.ok(device.integrity().evaluate()).single.actions.single.run());
      }
      await devices.sync();
      // +600 and +500 on -600: 500 set aside by nobody — named, not left silent.
      for (final device in devices.both) {
        expect(
          Device.ok(await Ledger(device.store).listGoalEnvelopes()).envelopes.single.amountMinor,
          Int64(500),
        );
        final issues = Device.ok(device.integrity().evaluate());
        expect(issues.map((i) => (i.code, i.facts['overshootMinor'])), [
          ('goal.repairs_made_apart', '500'),
        ]);
        // Both people undo it, offline: one entry.
        Device.ok(await issues.single.actions.single.run());
      }
      await devices.sync();
      for (final device in devices.both) {
        expect(
          Device.ok(await Ledger(device.store).listGoalEnvelopes()).envelopes.single.amountMinor,
          Int64.ZERO,
        );
        expect(Device.ok(device.store.goalAllocations.conflicts()), isEmpty);
        expect(Device.ok(device.integrity().evaluate()), isEmpty);
      }
    });

    test('an archived goal emptied on two devices that read different entries: one issue, '
        'cleared with one repair', () async {
      await setUpLedger();
      final bike = await goal(laptop);
      await devices.sync();
      Device.ok(await laptop.archiveGoal(bike));
      Device.ok(await entry(phone, allocate, 1200, target: bike));
      await devices.sync();
      // The phone has 50 more that the laptop has not received: it reads 1250, the laptop 1200.
      await raw(devices.phone, AllocationKind.ALLOCATION_KIND_ALLOCATE, bike, 50);
      for (final device in devices.both) {
        final issue = Device.ok(device.integrity().evaluate()).single;
        Device.ok(await issue.actions.singleWhere((a) => a.code == 'withdraw_all').run());
      }
      await devices.sync();
      // 1250 - 1200 - 1250 = -1200: below zero by what the two repairs made apart overshot, and by
      // nothing else, so it is listed as that and not a second time as a deficit (ADR-186).
      final apart = Device.ok(devices.laptop.integrity().evaluate()).single;
      expect(apart.code, 'goal.repairs_made_apart');
      expect(apart.facts['overshootMinor'], '1200');
      Device.ok(await apart.actions.single.run());
      await devices.sync();
      for (final device in devices.both) {
        expect(
          Device.ok(await Ledger(device.store).listGoalEnvelopes()).envelopes.single.amountMinor,
          Int64.ZERO,
        );
        expect(Device.ok(device.integrity().evaluate()), isEmpty);
      }
    });

    test('a group repaired again from the merged entries is settled, not listed again', () async {
      await setUpLedger();
      final bike = await goal(laptop);
      await devices.sync();
      Device.ok(await laptop.archiveGoal(bike));
      Device.ok(await entry(phone, allocate, 1200, target: bike));
      await devices.sync();
      await raw(devices.phone, AllocationKind.ALLOCATION_KIND_ALLOCATE, bike, 50);
      for (final device in devices.both) {
        final issue = Device.ok(device.integrity().evaluate()).single;
        Device.ok(await issue.actions.singleWhere((a) => a.code == 'withdraw_all').run());
      }
      await devices.sync();
      // 25 more went out since, which no repair read, so the deficit is listed beside the overshoot.
      // The person picks it: computed from every entry, the group with them.
      await raw(devices.phone, AllocationKind.ALLOCATION_KIND_WITHDRAW, bike, 25);
      expect(
        Device.ok(devices.phone.integrity().evaluate()).map((i) => i.code),
        unorderedEquals(['goal.envelope_below_zero', 'goal.repairs_made_apart']),
      );
      final deficit = Device.ok(devices.phone.integrity().evaluate())
          .singleWhere((i) => i.code == 'goal.envelope_below_zero');
      Device.ok(await deficit.actions.single.run());
      await devices.sync();
      for (final device in devices.both) {
        expect(Device.ok(device.integrity().evaluate()), isEmpty);
      }
    });

    /// Three devices that hold an envelope of 1000 after a sync; each withdraws offline (800, 700,
    /// 600), they sync and all read -1100, and then their reads diverge: the laptop takes 100 more and
    /// the phone 50, neither synced. [body] runs on them; the stores are closed after it.
    Future<void> threeReadsApart(Future<void> Function(TwoDevices three, String bike) body) async {
      final three = await TwoDevices.create(withTablet: true);
      try {
        final ledgers = [for (final d in three.all) Ledger(d.store, clock: tick)];
        final first = ledgers.first;
        Device.ok(
          await first.createAccount(
            wire.CreateAccountRequest(
              name: 'Wallet',
              type: wire.AccountType.ACCOUNT_TYPE_CASH,
              isActive: true,
              eligibleForGoals: true,
              balances: [wire.CurrencyBalance(currency: 'PLN', amountMinor: Int64(100000))],
            ),
          ),
        );
        final bike = await goal(first);
        Device.ok(await entry(first, allocate, 1000, target: bike));
        await three.sync();
        for (final (ledger, amount) in [(ledgers[0], 800), (ledgers[1], 700), (ledgers[2], 600)]) {
          Device.ok(await entry(ledger, withdraw, amount, source: bike));
        }
        await three.sync();
        await raw(three.laptop, AllocationKind.ALLOCATION_KIND_WITHDRAW, bike, 100);
        await raw(three.phone, AllocationKind.ALLOCATION_KIND_WITHDRAW, bike, 50);
        await body(three, bike);
      } finally {
        await three.dispose();
      }
    }

    Future<int> envelopeOf(Device device) async =>
        Device.ok(await Ledger(device.store).listGoalEnvelopes()).envelopes.single.amountMinor
            .toInt();

    test(
      'three devices repairing from three different reads: one undo settles the overshoot',
      () => threeReadsApart((three, bike) async {
        // -1200, -1150 and -1100: three repairs, three ids, none of which saw another.
        for (final device in three.all) {
          Device.ok(await Device.ok(device.integrity().evaluate()).single.actions.single.run());
        }
        await three.sync();
        // Entries -1250, repairs +3450: 2200 set aside by nobody, named as one group of three.
        for (final device in three.all) {
          expect(await envelopeOf(device), 2200);
          final issues = Device.ok(device.integrity().evaluate());
          expect(issues.map((i) => (i.code, i.facts['overshootMinor'])), [
            ('goal.repairs_made_apart', '2200'),
          ]);
          // All three people undo it, offline: one entry.
          Device.ok(await issues.single.actions.single.run());
        }
        await three.sync();
        for (final device in three.all) {
          expect(await envelopeOf(device), 0);
          expect(Device.ok(device.store.goalAllocations.conflicts()), isEmpty);
          expect(Device.ok(device.integrity().evaluate()), isEmpty);
        }
      }),
    );

    // The overshoot depends on what each repair read, so on the order the devices synced and
    // repaired in; that it is named exactly, and undone by one entry, must not. Main's run
    // 44124134602 met the order where the phone's repair had seen the laptop's: 1100, not 2200.
    // Every order of the three repairs, each device online (syncing just before its repair and just
    // after it, so the next device to sync reads it) or offline.
    const names = ['laptop', 'phone', 'tablet'];
    for (final order in const [
      [0, 1, 2],
      [0, 2, 1],
      [1, 0, 2],
      [1, 2, 0],
      [2, 0, 1],
      [2, 1, 0],
    ]) {
      for (var syncs = 0; syncs < 8; syncs++) {
        final online = [
          for (final i in order)
            if (syncs & (1 << i) != 0) names[i],
        ];
        // What the merged envelope must be. At most one device online: no repair saw another's, the
        // three overshoot together by 2200. Two online: the second read the first's repair and the
        // entries behind it and repaired only what was left; with the offline device's 1100 the
        // envelope ends 1100 above zero. All three online: the last read everything, and it is zero.
        final expected = switch (online.length) {
          0 || 1 => 2200,
          2 => 1100,
          _ => 0,
        };
        test(
          'repairs in the order ${order.map((i) => names[i]).join(', ')}, '
          '${online.isEmpty ? 'none' : online.join(' and ')} online: '
          'the overshoot named is the envelope, and one undo settles it',
          () => threeReadsApart((three, bike) async {
            for (final i in order) {
              final device = three.all[i];
              if (syncs & (1 << i) != 0) await device.syncNow();
              final deficit = Device.ok(device.integrity().evaluate())
                  .where((issue) => issue.code == 'goal.envelope_below_zero');
              // Only a device that synced can find the others' repairs already balance what it reads.
              if (deficit.isEmpty) {
                expect(online, contains(names[i]), reason: '${names[i]} read no deficit offline');
                continue;
              }
              Device.ok(await deficit.single.actions.single.run());
              if (syncs & (1 << i) != 0) await device.syncNow();
            }
            await three.sync();
            final envelope = await envelopeOf(three.laptop);
            expect(envelope, expected);
            for (final device in three.all) {
              expect(await envelopeOf(device), envelope);
              final issues = Device.ok(device.integrity().evaluate());
              expect(
                issues.map((i) => (i.code, i.facts['overshootMinor'])),
                envelope == 0 ? isEmpty : [('goal.repairs_made_apart', '$envelope')],
              );
              // Everyone who sees it undoes it, offline.
              for (final issue in issues) {
                Device.ok(await issue.actions.single.run());
              }
            }
            await three.sync();
            for (final device in three.all) {
              expect(await envelopeOf(device), 0);
              expect(Device.ok(device.store.goalAllocations.conflicts()), isEmpty);
              expect(Device.ok(device.integrity().evaluate()), isEmpty);
            }
          }),
        );
      }
    }

    Future<List<String>> history(Ledger on, [String? goalId]) async => [
      for (final e in Device.ok(await on.listGoalAllocations(goalId: goalId)).allocations) e.id,
    ];

    test('an entry recorded after another device\'s had arrived is listed above it, although that '
        'device\'s clock was a day ahead', () async {
      await setUpLedger();
      final bike = await goal(laptop);
      await devices.sync();
      final ahead = Ledger(
        devices.laptop.store,
        clock: () => tick() + const Duration(days: 1).inMilliseconds,
      );
      final first = Device.ok(await entry(ahead, allocate, 100, target: bike));
      await devices.sync();
      final second = Device.ok(await entry(phone, allocate, 200, target: bike));
      expect(second.createdAtMs < first.createdAtMs, isTrue);
      await devices.sync();
      for (final ledger in both()) {
        expect(await history(ledger), [second.id, first.id]);
      }
    });

    test('entries recorded on two devices apart are listed by the time each clock said, however '
        'many each device recorded, and the same on both', () async {
      await setUpLedger();
      final bike = await goal(laptop);
      await devices.sync();
      final three = [
        for (var i = 0; i < 3; i++) Device.ok(await entry(laptop, allocate, 100, target: bike)).id,
      ];
      final later = Device.ok(await entry(phone, allocate, 200, target: bike)).id;
      await devices.sync();
      for (final ledger in both()) {
        expect(await history(ledger), [later, ...three.reversed]);
      }
    });

    test('two devices that record after one entry of a clock far ahead: entries of one place fall '
        'by what their own clocks said', () async {
      await setUpLedger();
      final bike = await goal(laptop);
      final far = const Duration(days: 1).inMilliseconds;
      final first = Device.ok(
        await entry(Ledger(devices.laptop.store, clock: () => far), allocate, 1, target: bike),
      ).id;
      await devices.sync();
      // Both number their entries from the same one, so the two devices' numbers meet in pairs.
      var laptopClock = 1000;
      var phoneClock = 2000;
      final fromLaptop = Ledger(devices.laptop.store, clock: () => laptopClock++);
      final fromPhone = Ledger(devices.phone.store, clock: () => phoneClock++);
      final pairs = <List<String>>[];
      for (var i = 0; i < 8; i++) {
        final older = Device.ok(await entry(fromLaptop, allocate, 1, target: bike)).id;
        final newer = Device.ok(await entry(fromPhone, allocate, 1, target: bike)).id;
        pairs.add([newer, older]);
      }
      await devices.sync();
      for (final ledger in both()) {
        expect(await history(ledger), [...pairs.reversed.expand((pair) => pair), first]);
      }
    });

    test('an entry a sync delivers between the numbering of a new one and its write is listed '
        'below it', () async {
      await setUpLedger();
      final bike = await goal(laptop);
      await devices.sync();
      final ahead = Ledger(devices.phone.store, clock: () => 9000000);
      final delivered = Device.ok(await entry(ahead, allocate, 100, target: bike)).id;
      final name = 'goal_allocations:$delivered';
      final sent = devices.phone.zen.outgoing(name)!;
      // Queued, not awaited: the new entry below is decided before it is applied, written after.
      final receive = devices.laptop.zen.receive([ZenIncomingRecord(name, sent.payload, null)]);
      final added = Device.ok(await entry(laptop, allocate, 200, target: bike)).id;
      expect(Device.ok(await receive).problems, isEmpty);
      expect(await history(laptop), [added, delivered]);
    });

    test('one repair written without a number by an earlier build and with one by this one is one '
        'entry', () async {
      await setUpLedger();
      final bike = await goal(laptop);
      Device.ok(await entry(laptop, allocate, 1000, target: bike));
      await devices.sync();
      Device.ok(await entry(laptop, withdraw, 800, source: bike));
      Device.ok(await entry(phone, withdraw, 700, source: bike));
      await devices.sync();
      Device.ok(
        await Device.ok(devices.phone.integrity().evaluate()).single.actions.single.run(),
      );
      // The same record as an earlier build writes it: every field but the number.
      final repair = Device.ok(devices.phone.store.goalAllocations.list()).singleWhere(
        (e) => e.compensates.isNotEmpty,
      );
      final old = repair.deepCopy()..clearRecordedOrder();
      Device.ok(await devices.laptop.store.addGoalAllocation(old));
      await devices.sync();
      for (final device in devices.both) {
        expect(Device.ok(device.store.goalAllocations.conflicts()), isEmpty);
        expect(Device.ok(device.integrity().evaluate()), isEmpty);
        expect(
          Device.ok(device.store.goalAllocations.get(repair.id)).recordedOrder,
          repair.recordedOrder,
        );
      }
    });

    test('entries recorded apart in one millisecond are listed in one order on both', () async {
      await setUpLedger();
      final bike = await goal(laptop);
      await devices.sync();
      const instant = 5000000;
      final ids = [
        for (final device in devices.both)
          Device.ok(
            await entry(
              Ledger(device.store, clock: () => instant),
              allocate,
              100,
              target: bike,
            ),
          ).id,
      ];
      await devices.sync();
      for (final ledger in both()) {
        expect(await history(ledger), [...ids]..sort());
      }
    });

    test('a repair is one entry listed above everything it compensates, although the clocks had '
        'stepped back', () async {
      await setUpLedger();
      final bike = await goal(laptop);
      final car = await goal(laptop);
      Device.ok(await entry(laptop, allocate, 1000, target: bike));
      await devices.sync();
      // Both clocks step back to before the allocation; each withdrawal is still recorded after it,
      // and the second after the first.
      for (final device in devices.both) {
        final behind = Ledger(device.store, clock: () => 5);
        Device.ok(await entry(behind, withdraw, 400, source: bike));
        Device.ok(await entry(behind, withdraw, 400, source: bike));
      }
      await devices.sync();
      final read = await history(laptop, bike);
      // The phone alone records more on another goal before either repairs: the two histories now
      // differ, and the repair must not.
      for (var i = 0; i < 3; i++) {
        Device.ok(await entry(phone, allocate, 1, target: car));
      }
      for (final device in devices.both) {
        Device.ok(await Device.ok(device.integrity().evaluate()).single.actions.single.run());
      }
      // Compared before they meet: once synced, two numbers would merge to one and hide the
      // difference (`StorePolicies.goalAllocations`).
      final written = [
        for (final device in devices.both)
          Device.ok(
            device.store.goalAllocations.list(),
          ).singleWhere((e) => e.compensates.isNotEmpty).writeToBuffer(),
      ];
      expect(written.last, written.first);
      await devices.sync();
      for (final device in devices.both) {
        expect(Device.ok(device.store.goalAllocations.conflicts()), isEmpty);
        expect(Device.ok(device.integrity().evaluate()), isEmpty);
      }
      for (final ledger in both()) {
        final listed = await history(ledger, bike);
        expect(listed, hasLength(read.length + 1));
        expect(listed.sublist(1), read);
      }
      final after = Device.ok(
        await entry(Ledger(devices.phone.store, clock: () => 5), allocate, 1, target: bike),
      );
      expect((await history(phone)).first, after.id);
    });

    test('a goal reactivated on both devices merges, keeping the first moment', () async {
      await setUpLedger();
      final bike = await goal(laptop);
      await devices.sync();
      Device.ok(await laptop.archiveGoal(bike));
      Device.ok(await entry(phone, allocate, 1200, target: bike));
      await devices.sync();
      for (final device in devices.both) {
        final issue = Device.ok(device.integrity().evaluate()).single;
        Device.ok(await issue.actions.singleWhere((a) => a.code == 'reactivate_goal').run());
      }
      await devices.sync();
      for (final device in devices.both) {
        expect(Device.ok(device.store.goals.conflicts()), isEmpty);
        expect(Device.ok(device.store.goals.get(bike)).status, GoalState.GOAL_STATE_ACTIVE);
        expect(Device.ok(device.integrity().evaluate()), isEmpty);
      }
    });

    // jlogicsoftware/prudent#400.
    test('money is not taken out of a goal another device has reactivated', () async {
      await setUpLedger();
      final bike = await goal(laptop);
      await devices.sync();
      Device.ok(await laptop.archiveGoal(bike));
      Device.ok(await entry(phone, allocate, 500, target: bike));
      await devices.sync();
      // The phone's person has the issue open while the laptop's reactivates the goal.
      final stale = Device.ok(devices.phone.integrity().evaluate()).single;
      final settle = Device.ok(devices.laptop.integrity().evaluate()).single;
      Device.ok(await settle.actions.singleWhere((a) => a.code == 'reactivate_goal').run());
      await devices.sync();

      final refused = await stale.actions.singleWhere((a) => a.code == 'withdraw_all').run();

      expect(refused.errorOrNull, isA<ZenConflictError>());
      expect(refused.errorOrNull?.internalData?['code'], IntegrityRefusals.issueGone);
      await devices.sync();
      for (final device in devices.both) {
        expect(await envelopeOf(device), 500);
        expect(Device.ok(device.integrity().evaluate()), isEmpty);
      }
    });

    test('money is not taken out of a goal whose status is in conflict with a reactivation', () async {
      await setUpLedger();
      final bike = await goal(laptop);
      Device.ok(await laptop.completeGoal(bike));
      await devices.sync();
      // The phone reactivates and adds money; the laptop, later and apart, archives the empty goal.
      Device.ok(await phone.reactivateGoal(bike));
      Device.ok(await entry(phone, allocate, 500, target: bike));
      // jZen orders two versions by the millisecond they were written in: the archive has to be later.
      await Future<void>.delayed(const Duration(milliseconds: 20));
      Device.ok(await laptop.archiveGoal(bike));
      await devices.sync();
      for (final device in devices.both) {
        expect(Device.ok(device.store.goals.conflicts()), hasLength(1));
        // The latest version says archived, so the break is listed.
        final issue = Device.ok(device.integrity().evaluate()).single;
        expect(issue.code, 'goal.archived_holds_money');

        final refused = await issue.actions.singleWhere((a) => a.code == 'withdraw_all').run();

        expect(refused.errorOrNull?.internalData?['code'], IntegrityRefusals.issueGone);
        expect(await envelopeOf(device), 500);
      }
    });

    test('a status conflict on another goal does not keep money in an archived one', () async {
      await setUpLedger();
      final bike = await goal(laptop);
      final car = await goal(laptop);
      await devices.sync();
      Device.ok(await laptop.archiveGoal(bike));
      Device.ok(await entry(phone, allocate, 500, target: bike));
      Device.ok(await laptop.completeGoal(car));
      Device.ok(await phone.archiveGoal(car));
      await devices.sync();
      expect(Device.ok(devices.laptop.store.goals.conflicts()).single.id, car);
      final issue = Device.ok(devices.laptop.integrity().evaluate()).single;

      Device.ok(await issue.actions.singleWhere((a) => a.code == 'withdraw_all').run());

      expect(Device.ok(devices.laptop.integrity().evaluate()), isEmpty);
    });

    test('a reactivation that lands while the money is being taken out refuses it', () async {
      await setUpLedger();
      final bike = await goal(laptop);
      await devices.sync();
      Device.ok(await laptop.archiveGoal(bike));
      Device.ok(await entry(phone, allocate, 500, target: bike));
      await devices.sync();
      final store = devices.laptop.store;
      final withdrawAll = Device.ok(devices.laptop.integrity().evaluate()).single.actions
          .singleWhere((a) => a.code == 'withdraw_all');
      final active = Device.ok(store.goals.get(bike)).deepCopy()
        ..status = GoalState.GOAL_STATE_ACTIVE;

      // Not awaited: the reactivation is still being written when the repair is asked for, and lands before
      // the repair's own write.
      final reactivated = store.putGoal(active);
      final refused = await withdrawAll.run();
      Device.ok(await reactivated);

      expect(refused.errorOrNull?.internalData?['code'], IntegrityRefusals.issueGone);
      expect(await envelopeOf(devices.laptop), 500);
    });

    test('a repair whose goal or entries changed after the issue was read is refused', () async {
      await setUpLedger();
      final bike = await goal(laptop);
      Device.ok(await entry(laptop, allocate, 1000, target: bike));
      await devices.sync();
      Device.ok(await entry(laptop, withdraw, 800, source: bike));
      Device.ok(await entry(phone, withdraw, 700, source: bike));
      await devices.sync();
      final store = devices.laptop.store;
      final deficit = Device.ok(devices.laptop.integrity().evaluate()).single;
      // An entry arrives (here: is written) between reading the issue and choosing the repair.
      Device.ok(await entry(laptop, allocate, 100, target: bike));
      expect(await deficit.actions.single.run(), isA<ZenFailure<Object?>>());
      expect(Device.ok(store.goalAllocations.list()), hasLength(4));

      Device.ok(await entry(laptop, allocate, 400, target: bike));
      Device.ok(await laptop.archiveGoal(bike));
      Device.ok(await entry(phone, allocate, 50, target: bike));
      await devices.sync();
      final archived = Device.ok(devices.laptop.integrity().evaluate()).single;
      expect(archived.code, 'goal.archived_holds_money');
      // The goal renamed in between: reactivating must not write the old name back.
      final renamed = Device.ok(store.goals.get(bike)).deepCopy()..name = 'Racing bike';
      Device.ok(await store.putGoal(renamed));
      expect(
        await archived.actions.singleWhere((a) => a.code == 'reactivate_goal').run(),
        isA<ZenFailure<Object?>>(),
      );
      expect(Device.ok(store.goals.get(bike)).name, 'Racing bike');
      expect(Device.ok(store.goals.get(bike)).status, GoalState.GOAL_STATE_ARCHIVED);
    });

    test(
      'entries made offline on both devices are all kept, and the envelope is their sum',
      () async {
        await setUpLedger();
        final bike = await goal(laptop);
        await devices.sync();
        Device.ok(await entry(laptop, allocate, 1000, target: bike));
        Device.ok(await entry(phone, allocate, 2000, target: bike));
        await devices.sync();
        for (final ledger in both()) {
          final envelopes = Device.ok(await ledger.listGoalEnvelopes()).envelopes;
          expect(envelopes.single.amountMinor, Int64(3000));
          expect(Device.ok(await ledger.listGoalAllocations()).allocations, hasLength(2));
        }
      },
    );

    test('two withdrawals offline take the envelope below zero: allocate the deficit', () async {
      await setUpLedger();
      final bike = await goal(laptop);
      Device.ok(await entry(laptop, allocate, 1000, target: bike));
      await devices.sync();
      Device.ok(await entry(laptop, withdraw, 800, source: bike));
      Device.ok(await entry(phone, withdraw, 700, source: bike));
      await devices.sync();
      for (final device in devices.both) {
        final issues = Device.ok(device.integrity().evaluate());
        expect(issues.map((i) => (i.code, i.facts['deficitMinor'])), [
          ('goal.envelope_below_zero', '500'),
        ]);
      }
      final issue = Device.ok(devices.phone.integrity().evaluate()).single;
      Device.ok(await issue.actions.single.run());
      await devices.sync();
      for (final ledger in both()) {
        expect(
          Device.ok(await ledger.listGoalEnvelopes()).envelopes.single.amountMinor,
          Int64.ZERO,
        );
        // The history only grew: four entries, none edited.
        expect(Device.ok(await ledger.listGoalAllocations()).allocations, hasLength(4));
      }
      for (final device in devices.both) {
        expect(Device.ok(device.integrity().evaluate()), isEmpty);
      }
    });

    test('an envelope below zero is not free money: no allocation draws on the deficit, and '
        'repairing it leaves free money where it was', () async {
      await setUpLedger();
      final bike = await goal(laptop);
      final trip = await goal(laptop);
      Device.ok(await entry(laptop, allocate, 1000, target: bike));
      await devices.sync();
      Device.ok(await entry(laptop, withdraw, 800, source: bike));
      Device.ok(await entry(phone, withdraw, 700, source: bike));
      await devices.sync();
      Future<int> free(Ledger on) async =>
          Device.ok(await on.freeMoney()).value.currencies.single.freeMinor.toInt();
      for (final ledger in both()) {
        expect(await free(ledger), 10000);
        expect(statusOf(await entry(ledger, allocate, 10500, target: trip)), 409);
      }
      final issue = Device.ok(devices.phone.integrity().evaluate()).single;
      Device.ok(await issue.actions.single.run());
      await devices.sync();
      for (final ledger in both()) {
        expect(await free(ledger), 10000);
      }
    });

    test('an envelope below zero does not offset what another goal of the currency holds', () async {
      await setUpLedger();
      final bike = await goal(laptop);
      final trip = await goal(laptop);
      Device.ok(await entry(laptop, allocate, 1000, target: bike));
      Device.ok(await entry(laptop, allocate, 3000, target: trip));
      await devices.sync();
      Device.ok(await entry(laptop, withdraw, 800, source: bike));
      Device.ok(await entry(phone, withdraw, 700, source: bike));
      await devices.sync();
      for (final ledger in both()) {
        final money = Device.ok(await ledger.freeMoney());
        expect(money.unsettled, isEmpty);
        expect(money.value.currencies.single.allocatedMinor, Int64(3000));
        expect(money.value.currencies.single.freeMinor, Int64(7000));
        expect(statusOf(await entry(ledger, allocate, 7001, target: trip)), 409);
      }
      // What is free can still be set aside, to the last minor unit.
      Device.ok(await entry(laptop, allocate, 7000, target: trip));
      expect(
        Device.ok(await laptop.freeMoney()).value.currencies.single.freeMinor,
        Int64.ZERO,
      );
    });

    test('an archived goal whose envelope is below zero adds nothing to free money', () async {
      await setUpLedger();
      final bike = await goal(laptop);
      final trip = await goal(laptop);
      Device.ok(await entry(laptop, allocate, 1000, target: bike));
      await devices.sync();
      // The laptop empties the goal and archives it; the phone, offline, withdraws from it too.
      Device.ok(await entry(laptop, withdraw, 1000, source: bike));
      Device.ok(await laptop.archiveGoal(bike));
      Device.ok(await entry(phone, withdraw, 700, source: bike));
      await devices.sync();
      for (final ledger in both()) {
        final envelopes = Device.ok(await ledger.listGoalEnvelopes()).envelopes;
        expect(envelopes.singleWhere((e) => e.goalId == bike).amountMinor, Int64(-700));
        final money = Device.ok(await ledger.freeMoney()).value.currencies.single;
        expect(money.allocatedMinor, Int64.ZERO);
        expect(money.freeMinor, Int64(10000));
        expect(statusOf(await entry(ledger, allocate, 10001, target: trip)), 409);
      }
    });

    test('filling an envelope below zero by hand: an allocation lowers free money only above the '
        'deficit and is still capped by it, and a move raises it', () async {
      await setUpLedger();
      final bike = await goal(laptop);
      final trip = await goal(laptop);
      Device.ok(await entry(laptop, allocate, 1000, target: bike));
      Device.ok(await entry(laptop, allocate, 3000, target: trip));
      await devices.sync();
      Device.ok(await entry(laptop, withdraw, 800, source: bike));
      Device.ok(await entry(phone, withdraw, 700, source: bike));
      await devices.sync();
      Future<int> free() async =>
          Device.ok(await laptop.freeMoney()).value.currencies.single.freeMinor.toInt();
      expect(await free(), 7000);
      // -500 to -200: the allocation only fills the deficit.
      Device.ok(await entry(laptop, allocate, 300, target: bike));
      expect(await free(), 7000);
      // Nothing is free, so filling the rest by an allocation is refused.
      Device.ok(await entry(laptop, allocate, 7000, target: trip));
      expect(await free(), 0);
      expect(statusOf(await entry(laptop, allocate, 200, target: bike)), 409);
      // A move of 500 leaves 9500 in one goal and 300 in the other: 200 of it filled the deficit.
      Device.ok(
        await entry(
          laptop,
          wire.GoalAllocationKind.GOAL_ALLOCATION_KIND_MOVE,
          500,
          source: trip,
          target: bike,
        ),
      );
      expect(await free(), 200);
    });

    test('a deficit filled by a person on one device and by the repair on the other: both entries '
        'count, nothing is listed (ADR-184), and a withdrawal takes the extra back', () async {
      await setUpLedger();
      final bike = await goal(laptop);
      final trip = await goal(laptop);
      Device.ok(await entry(laptop, allocate, 1000, target: bike));
      Device.ok(await entry(laptop, allocate, 3000, target: trip));
      await devices.sync();
      Device.ok(await entry(laptop, withdraw, 800, source: bike));
      Device.ok(await entry(phone, withdraw, 700, source: bike));
      await devices.sync();
      // Offline, the laptop fills the deficit from the other goal and sets aside all that is free;
      // the phone applies the repair.
      const move = wire.GoalAllocationKind.GOAL_ALLOCATION_KIND_MOVE;
      final filled = Device.ok(await entry(laptop, move, 500, source: trip, target: bike));
      Device.ok(await entry(laptop, allocate, 7500, target: trip));
      final repair = Device.ok(devices.phone.integrity().evaluate()).single;
      expect(repair.code, 'goal.envelope_below_zero');
      Device.ok(await repair.actions.single.run());
      await devices.sync();

      Future<int> held(Ledger on, String goalId) async => Device.ok(await on.listGoalEnvelopes())
          .envelopes
          .singleWhere((e) => e.goalId == goalId)
          .amountMinor
          .toInt();
      Future<int> free(Ledger on) async =>
          Device.ok(await on.freeMoney()).value.currencies.single.freeMinor.toInt();
      for (final ledger in both()) {
        expect(await held(ledger, bike), 500);
        expect(await held(ledger, trip), 10000);
        expect(await free(ledger), -500);
      }
      for (final device in devices.both) {
        expect(Device.ok(device.integrity().evaluate()), isEmpty);
      }
      Device.ok(await entry(phone, withdraw, 500, source: bike));
      await devices.sync();
      for (final ledger in both()) {
        expect(await held(ledger, bike), 0);
        expect(await free(ledger), 0);
      }

      // Nothing stored tells the laptop's entry from one it makes now, holding the repair: the
      // repair is numbered just above what it read, so both stand above it and neither is in it.
      Device.ok(await entry(laptop, withdraw, 100, source: trip));
      final later = Device.ok(await entry(laptop, allocate, 100, target: bike));
      final stored = {
        for (final e in Device.ok(devices.laptop.store.goalAllocations.list())) e.id: e,
      };
      final written = stored.values.singleWhere((e) => e.compensates.isNotEmpty);
      for (final id in [filled.id, later.id]) {
        expect(written.compensates, isNot(contains(id)));
        expect(stored[id]!.recordedOrder, greaterThan(written.recordedOrder));
      }
      await devices.sync();
      for (final device in devices.both) {
        expect(Device.ok(device.integrity().evaluate()), isEmpty);
        expect(Device.ok(device.store.goalAllocations.conflicts()), isEmpty);
      }
    });

    Future<void> apply(Device device, String code) async {
      final issue = Device.ok(device.integrity().evaluate()).singleWhere((i) => i.code == code);
      Device.ok(await issue.actions.single.run());
    }

    // The undo is computed from the repairs and what they read (ADR-185), so an entry of a person's
    // own that only one device holds neither changes it nor is taken out by it.
    for (final own in [200, 500, 2000]) {
      test('an overshoot undone on both devices, one holding a person\'s own $own more: one undo is '
          'written and the $own stays in the goal', () async {
        await setUpLedger();
        final bike = await goal(laptop);
        Device.ok(await entry(laptop, allocate, 1000, target: bike));
        await devices.sync();
        Device.ok(await entry(laptop, withdraw, 800, source: bike));
        Device.ok(await entry(phone, withdraw, 700, source: bike));
        await devices.sync();
        // Repairs from different reads: the laptop's has 100 more to count.
        Device.ok(await entry(laptop, allocate, 100, target: bike));
        for (final device in devices.both) {
          await apply(device, 'goal.envelope_below_zero');
        }
        await devices.sync();
        Device.ok(await entry(laptop, allocate, own, target: bike));
        for (final device in devices.both) {
          await apply(device, 'goal.repairs_made_apart');
        }
        await devices.sync();
        for (final device in devices.both) {
          expect(await envelopeOf(device), own);
          expect(Device.ok(device.store.goalAllocations.conflicts()), isEmpty);
          expect(Device.ok(device.integrity().evaluate()), isEmpty);
        }
      });
    }

    test('a third repair that arrives after an undo: what is listed is what is still too much, and '
        'a person\'s own entry stays', () => threeReadsApart((three, bike) async {
      for (final device in three.all) {
        await apply(device, 'goal.envelope_below_zero');
      }
      // The laptop and the phone settle theirs; the tablet, away, has repaired 1100 as well.
      for (final device in [three.laptop, three.phone, three.laptop]) {
        await device.syncNow();
      }
      await apply(three.laptop, 'goal.repairs_made_apart');
      expect(await envelopeOf(three.laptop), 0);
      Device.ok(await entry(Ledger(three.laptop.store, clock: tick), allocate, 1500, target: bike));
      await three.sync();
      for (final device in three.all) {
        expect(await envelopeOf(device), 2600);
        final issues = Device.ok(device.integrity().evaluate());
        expect(issues.map((i) => (i.code, i.facts['overshootMinor'])), [
          ('goal.repairs_made_apart', '1100'),
        ]);
        Device.ok(await issues.single.actions.single.run());
      }
      await three.sync();
      for (final device in three.all) {
        expect(await envelopeOf(device), 1500);
        expect(Device.ok(device.store.goalAllocations.conflicts()), isEmpty);
        expect(Device.ok(device.integrity().evaluate()), isEmpty);
      }
    }));

    test('two undos of different groups of repairs, made apart: named once, and a person\'s own '
        'entry stays', () => threeReadsApart((three, bike) async {
      for (final device in three.all) {
        await apply(device, 'goal.envelope_below_zero');
      }
      for (final device in [three.laptop, three.phone, three.laptop]) {
        await device.syncNow();
      }
      // The laptop undoes two repairs; the tablet, which has received all three, undoes three.
      await apply(three.laptop, 'goal.repairs_made_apart');
      await three.tablet!.syncNow();
      await apply(three.tablet!, 'goal.repairs_made_apart');
      Device.ok(
        await entry(Ledger(three.tablet!.store, clock: tick), allocate, 1500, target: bike),
      );
      await three.sync();
      for (final device in three.all) {
        final issues = Device.ok(device.integrity().evaluate())
            .where((i) => i.code == 'goal.repairs_made_apart');
        expect(issues, hasLength(1));
        Device.ok(await issues.single.actions.single.run());
      }
      await three.sync();
      for (final device in three.all) {
        expect(await envelopeOf(device), 1500);
        expect(Device.ok(device.store.goalAllocations.conflicts()), isEmpty);
        expect(Device.ok(device.integrity().evaluate()), isEmpty);
      }
    }));

    /// Hands one entry of [from] to [to] and no other: a sync that has delivered only part.
    Future<void> deliver(Device from, Device to, GoalAllocation e) async {
      final name = 'goal_allocations:${e.id}';
      final sent = from.zen.outgoing(name)!;
      final report = Device.ok(
        await to.zen.receive([ZenIncomingRecord(name, sent.payload, null)]),
      );
      expect(report.problems, isEmpty);
    }

    test('an undo offered before an entry a repair lists has arrived is refused once it arrives, and '
        'the overshoot is listed again as it is', () async {
      await setUpLedger();
      final bike = await goal(laptop);
      Device.ok(await entry(laptop, allocate, 1000, target: bike));
      await devices.sync();
      Device.ok(await entry(laptop, withdraw, 800, source: bike));
      Device.ok(await entry(phone, withdraw, 700, source: bike));
      await devices.sync();
      await apply(devices.laptop, 'goal.envelope_below_zero');
      final held = {for (final e in Device.ok(devices.phone.store.goalAllocations.list())) e.id};
      // The phone counts 600 more than the laptop; its ledger would refuse a withdrawal at -500.
      expect(statusOf(await entry(phone, withdraw, 600, source: bike)), 409);
      await raw(devices.phone, AllocationKind.ALLOCATION_KIND_WITHDRAW, bike, 600);
      await apply(devices.phone, 'goal.envelope_below_zero');
      final written = [
        for (final e in Device.ok(devices.phone.store.goalAllocations.list()))
          if (!held.contains(e.id)) e,
      ];
      IntegrityIssue listed() => Device.ok(devices.laptop.integrity().evaluate()).singleWhere(
        (i) => i.code == 'goal.repairs_made_apart',
      );
      await deliver(devices.phone, devices.laptop, written.singleWhere((e) => e.compensates.isNotEmpty));
      final early = listed();
      expect(early.facts['overshootMinor'], isNull, reason: 'not known while the 600 is missing');
      await deliver(devices.phone, devices.laptop, written.singleWhere((e) => e.compensates.isEmpty));
      expect(await early.actions.single.run(), isA<ZenFailure<Object?>>());
      expect(listed().facts['overshootMinor'], '500');
      Device.ok(await listed().actions.single.run());
      expect(await envelopeOf(devices.laptop), 0);
    });

    test('deficit repairs made apart, and withdrawals from the archived goal made apart after them: '
        'two groups over the same entries are listed once', () async {
      await setUpLedger();
      final bike = await goal(laptop);
      Device.ok(await entry(laptop, allocate, 1000, target: bike));
      await devices.sync();
      Device.ok(await entry(laptop, withdraw, 800, source: bike));
      Device.ok(await entry(phone, withdraw, 700, source: bike));
      await devices.sync();
      await raw(devices.laptop, AllocationKind.ALLOCATION_KIND_WITHDRAW, bike, 100);
      // Offline, each device repairs its deficit, archives the goal at zero, and empties it again.
      for (final (device, ledger) in [(devices.laptop, laptop), (devices.phone, phone)]) {
        await apply(device, 'goal.envelope_below_zero');
        Device.ok(await ledger.archiveGoal(bike));
        await raw(device, AllocationKind.ALLOCATION_KIND_ALLOCATE, bike, 100);
        final archived = Device.ok(device.integrity().evaluate()).single;
        Device.ok(await archived.actions.singleWhere((a) => a.code == 'withdraw_all').run());
      }
      await devices.sync();
      for (final device in devices.both) {
        final issues = Device.ok(device.integrity().evaluate())
            .where((i) => i.code == 'goal.repairs_made_apart');
        expect(issues.map((i) => i.facts['overshootMinor']), ['500']);
        Device.ok(await issues.single.actions.single.run());
      }
      await devices.sync();
      for (final device in devices.both) {
        expect(await envelopeOf(device), 0);
        expect(Device.ok(device.integrity().evaluate()), isEmpty);
      }
    });

    test('an undo is refused once another repair of the goal has arrived, and not because a person\'s '
        'own entry has', () => threeReadsApart((three, bike) async {
      for (final device in three.all) {
        await apply(device, 'goal.envelope_below_zero');
      }
      for (final device in [three.laptop, three.phone, three.laptop]) {
        await device.syncNow();
      }
      IntegrityAction offered(Device device) => Device.ok(device.integrity().evaluate())
          .singleWhere((i) => i.code == 'goal.repairs_made_apart')
          .actions
          .single;
      final stale = offered(three.laptop);
      await three.tablet!.syncNow();
      await three.laptop.syncNow();
      expect(await stale.run(), isA<ZenFailure<void>>());
      final current = offered(three.laptop);
      Device.ok(await entry(Ledger(three.laptop.store, clock: tick), allocate, 300, target: bike));
      Device.ok(await current.run());
      expect(await envelopeOf(three.laptop), 300);
    }));

    // jlogicsoftware/prudent#394.
    test('a repair that arrives before an entry it lists: no repair is written over the gap, the '
        'break stays listed, and once the entry is here a person\'s own entry stays whole', () async {
      await setUpLedger();
      final bike = await goal(laptop);
      Device.ok(await entry(laptop, allocate, 1000, target: bike));
      await devices.sync();
      Device.ok(await entry(laptop, withdraw, 800, source: bike));
      Device.ok(await entry(phone, withdraw, 700, source: bike));
      await devices.sync();
      await apply(devices.laptop, 'goal.envelope_below_zero');
      final late = await raw(devices.phone, AllocationKind.ALLOCATION_KIND_WITHDRAW, bike, 600);
      await apply(devices.phone, 'goal.envelope_below_zero');
      final repair = Device.ok(devices.phone.store.goalAllocations.list()).singleWhere(
        (e) => e.compensates.contains(late.id),
      );
      await deliver(devices.phone, devices.laptop, repair);
      Device.ok(await entry(laptop, allocate, 800, target: bike));

      final held = Device.ok(devices.laptop.store.goalAllocations.list()).length;
      final issue = Device.ok(devices.laptop.integrity().evaluate()).single;
      expect(issue.code, 'goal.repairs_made_apart');
      expect(issue.facts, isNot(contains('overshootMinor')));
      final refused = await issue.actions.single.run();
      expect(refused.errorOrNull?.internalData?['code'], IntegrityRefusals.entriesMissing);
      expect(Device.ok(devices.laptop.store.goalAllocations.list()), hasLength(held));

      await devices.sync();
      // Shown before the entry came: the amount is known only to a new look at the issues.
      final stale = await issue.actions.single.run();
      expect(stale.errorOrNull?.internalData?['code'], IntegrityRefusals.issueGone);
      for (final device in devices.both) {
        final listed = Device.ok(device.integrity().evaluate()).single;
        expect((listed.code, listed.facts['overshootMinor']), ('goal.repairs_made_apart', '500'));
        Device.ok(await listed.actions.single.run());
      }
      // Shown over the gap, refused after it too: it was never computed.
      expect(await issue.actions.single.run(), isA<ZenFailure<Object?>>());
      await devices.sync();
      for (final device in devices.both) {
        expect(await envelopeOf(device), 800);
        expect(Device.ok(device.integrity().evaluate()), isEmpty);
      }
    });

    for (final archived in [false, true]) {
      test('while an entry a repair lists is missing, ${archived ? 'an archived goal that holds money '
                'is listed and not emptied' : 'an envelope below zero is listed and not filled'}', () async {
        await setUpLedger();
        final bike = await goal(laptop);
        Device.ok(await entry(laptop, allocate, 1000, target: bike));
        await devices.sync();
        Device.ok(await entry(laptop, withdraw, 800, source: bike));
        Device.ok(await entry(phone, withdraw, 700, source: bike));
        await devices.sync();
        // The phone's repair of 600 reads 100 more than the laptop holds.
        final late = await raw(devices.phone, AllocationKind.ALLOCATION_KIND_WITHDRAW, bike, 100);
        await apply(devices.phone, 'goal.envelope_below_zero');
        final repair = Device.ok(devices.phone.store.goalAllocations.list()).singleWhere(
          (e) => e.compensates.isNotEmpty,
        );
        await deliver(devices.phone, devices.laptop, repair);
        // Without the 100 the laptop reads 100.
        expect(await envelopeOf(devices.laptop), 100);
        if (archived) {
          final stored = Device.ok(devices.laptop.store.goals.get(bike));
          Device.ok(
            await devices.laptop.store.putGoal(
              stored.deepCopy()..status = GoalState.GOAL_STATE_ARCHIVED,
            ),
          );
        } else {
          await raw(devices.laptop, AllocationKind.ALLOCATION_KIND_WITHDRAW, bike, 300);
        }
        final (issueCode, actionCode) = archived
            ? ('goal.archived_holds_money', 'withdraw_all')
            : ('goal.envelope_below_zero', 'allocate_deficit');
        IntegrityIssue listed() => Device.ok(devices.laptop.integrity().evaluate()).single;
        IntegrityAction offered() => listed().actions.singleWhere((a) => a.code == actionCode);
        expect(listed().code, issueCode);
        final refused = await offered().run();
        expect(refused.errorOrNull?.internalData?['code'], IntegrityRefusals.entriesMissing);
        if (archived) {
          // Reactivated meanwhile: waiting for the entry would not bring the repair back (ADR-190).
          final stale = offered();
          final stored = Device.ok(devices.laptop.store.goals.get(bike));
          Device.ok(
            await devices.laptop.store.putGoal(
              stored.deepCopy()..status = GoalState.GOAL_STATE_ACTIVE,
            ),
          );
          final settled = await stale.run();
          expect(settled.errorOrNull?.internalData?['code'], IntegrityRefusals.issueGone);
          Device.ok(await devices.laptop.store.putGoal(stored));
        }

        await deliver(devices.phone, devices.laptop, late);
        if (!archived) Device.ok(await offered().run());
        expect(await envelopeOf(devices.laptop), 0);
        expect(Device.ok(devices.laptop.integrity().evaluate()), isEmpty);
      });
    }

    for (final archivedAtZero in [false, true]) {
      test('a gap that breaks no other rule, ${archivedAtZero ? 'in an archived goal holding nothing, ' : ''}'
          'is listed, repairs nothing, and leaves when the entry is here', () async {
        await setUpLedger();
        final bike = await goal(laptop);
        Device.ok(await entry(laptop, allocate, 1000, target: bike));
        await devices.sync();
        Device.ok(await entry(laptop, withdraw, 800, source: bike));
        Device.ok(await entry(phone, withdraw, 700, source: bike));
        await devices.sync();
        final late = await raw(devices.phone, AllocationKind.ALLOCATION_KIND_WITHDRAW, bike, 100);
        await apply(devices.phone, 'goal.envelope_below_zero');
        final repair = Device.ok(devices.phone.store.goalAllocations.list()).singleWhere(
          (e) => e.compensates.isNotEmpty,
        );
        await deliver(devices.phone, devices.laptop, repair);
        // Without the 100 the laptop reads 100: nothing but the gap is wrong.
        expect(await envelopeOf(devices.laptop), 100);
        if (archivedAtZero) {
          await raw(devices.laptop, AllocationKind.ALLOCATION_KIND_WITHDRAW, bike, 100);
          final stored = Device.ok(devices.laptop.store.goals.get(bike));
          Device.ok(
            await devices.laptop.store.putGoal(
              stored.deepCopy()..status = GoalState.GOAL_STATE_ARCHIVED,
            ),
          );
        }

        final held = Device.ok(devices.laptop.store.goalAllocations.list()).length;
        final issue = Device.ok(devices.laptop.integrity().evaluate()).single;
        expect(issue.code, 'goal.entries_missing');
        final refused = await issue.actions.single.run();
        expect(refused.errorOrNull?.internalData?['code'], IntegrityRefusals.entriesMissing);
        expect(Device.ok(devices.laptop.store.goalAllocations.list()), hasLength(held));

        await deliver(devices.phone, devices.laptop, late);
        expect(await issue.actions.single.run(), isA<ZenSuccess<Object?>>());
        expect(
          Device.ok(devices.laptop.integrity().evaluate()).map((i) => i.code),
          archivedAtZero ? ['goal.envelope_below_zero'] : isEmpty,
        );
      });
    }

    // jlogicsoftware/prudent#395.
    for (final own in [400, 500]) {
      test('an overshoot undone on one device and absorbed by a deficit repair on the others: named '
          'across the two kinds, and the $own a person added stays whole', () async {
        final three = await TwoDevices.create(withTablet: true);
        try {
          final [first, second, third] = [for (final d in three.all) Ledger(d.store, clock: tick)];
          Device.ok(
            await first.createAccount(
              wire.CreateAccountRequest(
                name: 'Wallet',
                type: wire.AccountType.ACCOUNT_TYPE_CASH,
                isActive: true,
                eligibleForGoals: true,
                balances: [wire.CurrencyBalance(currency: 'PLN', amountMinor: Int64(100000))],
              ),
            ),
          );
          final bike = await goal(first);
          Device.ok(await entry(first, allocate, 1000, target: bike));
          await three.sync();
          Device.ok(await entry(first, withdraw, 800, source: bike));
          Device.ok(await entry(second, withdraw, 700, source: bike));
          await three.sync();
          // Two repairs from two reads leave 500 too much on every device.
          await raw(three.phone, AllocationKind.ALLOCATION_KIND_WITHDRAW, bike, 600);
          await apply(three.laptop, 'goal.envelope_below_zero');
          await apply(three.phone, 'goal.envelope_below_zero');
          await three.sync();
          for (final device in three.all) {
            expect(await envelopeOf(device), 500);
          }
          // The phone and the tablet each take out 500, and the deficit is made good between them.
          Device.ok(await entry(second, withdraw, 500, source: bike));
          Device.ok(await entry(third, withdraw, 500, source: bike));
          for (final device in [three.phone, three.tablet!, three.phone]) {
            await device.syncNow();
          }
          expect(await envelopeOf(three.phone), -500);
          await apply(three.phone, 'goal.envelope_below_zero');
          // The laptop, away, adds money by hand and undoes the overshoot.
          Device.ok(await entry(first, allocate, own, target: bike));
          await apply(three.laptop, 'goal.repairs_made_apart');
          await three.sync();
          for (final device in three.all) {
            // Below zero when it is less than 500, and still not a deficit to fill: that would take it.
            expect(await envelopeOf(device), own - 500);
            final issue = Device.ok(device.integrity().evaluate()).single;
            expect((issue.code, issue.facts['overshootMinor']), ('goal.repairs_made_apart', '500'));
            Device.ok(await issue.actions.single.run());
          }
          await three.sync();
          for (final device in three.all) {
            expect(await envelopeOf(device), own);
            expect(Device.ok(device.store.goalAllocations.conflicts()), isEmpty);
            expect(Device.ok(device.integrity().evaluate()), isEmpty);
          }
        } finally {
          await three.dispose();
        }
      });
    }

    test('an archived goal that holds only an overshoot is listed once, and money added after it is '
        'reactivated is not used to fill what its repairs took out twice', () async {
      await setUpLedger();
      final bike = await goal(laptop);
      final car = await goal(laptop);
      Device.ok(await entry(laptop, allocate, 1000, target: bike));
      await devices.sync();
      Device.ok(await entry(laptop, withdraw, 800, source: bike));
      Device.ok(await entry(phone, withdraw, 700, source: bike));
      Device.ok(await laptop.archiveGoal(car));
      Device.ok(await entry(phone, allocate, 1200, target: car));
      await devices.sync();
      await raw(devices.phone, AllocationKind.ALLOCATION_KIND_WITHDRAW, bike, 600);
      await raw(devices.phone, AllocationKind.ALLOCATION_KIND_ALLOCATE, car, 50);
      for (final device in devices.both) {
        for (final issue in Device.ok(device.integrity().evaluate())) {
          Device.ok(await issue.actions.singleWhere((a) => a.code != 'reactivate_goal').run());
        }
      }
      await devices.sync();
      // The bike holds 500 nobody put there, and is archived; the car, at -1200, is in use again.
      final stored = Device.ok(devices.laptop.store.goals.get(bike));
      Device.ok(
        await devices.laptop.store.putGoal(
          stored.deepCopy()..status = GoalState.GOAL_STATE_ARCHIVED,
        ),
      );
      Device.ok(await laptop.reactivateGoal(car));
      Device.ok(await entry(laptop, allocate, 500, target: car));
      await devices.sync();
      for (final device in devices.both) {
        final issues = Device.ok(device.integrity().evaluate());
        expect(issues.map((i) => i.code), ['goal.repairs_made_apart', 'goal.repairs_made_apart']);
        for (final issue in issues) {
          Device.ok(await issue.actions.single.run());
        }
      }
      await devices.sync();
      for (final ledger in both()) {
        expect(
          {
            for (final e in Device.ok(await ledger.listGoalEnvelopes()).envelopes)
              e.goalId: e.amountMinor.toInt(),
          },
          {bike: 0, car: 500},
        );
      }
      for (final device in devices.both) {
        expect(Device.ok(device.integrity().evaluate()), isEmpty);
      }
    });

    // jlogicsoftware/prudent#395, "Related".
    test('an archived goal emptied on one device and its overshoot undone on the other: one issue '
        'for the one break, and one entry settles it', () async {
      await setUpLedger();
      final bike = await goal(laptop);
      Device.ok(await entry(laptop, allocate, 1000, target: bike));
      await devices.sync();
      Device.ok(await entry(laptop, withdraw, 800, source: bike));
      Device.ok(await entry(phone, withdraw, 700, source: bike));
      await devices.sync();
      await raw(devices.phone, AllocationKind.ALLOCATION_KIND_WITHDRAW, bike, 600);
      for (final device in devices.both) {
        await apply(device, 'goal.envelope_below_zero');
      }
      await devices.sync();
      // 500 too much, 300 of a person's own, and the goal archived meanwhile: two breaks, both named.
      Device.ok(await entry(laptop, allocate, 300, target: bike));
      final stored = Device.ok(devices.laptop.store.goals.get(bike));
      Device.ok(
        await devices.laptop.store.putGoal(
          stored.deepCopy()..status = GoalState.GOAL_STATE_ARCHIVED,
        ),
      );
      await devices.sync();
      for (final device in devices.both) {
        expect(
          Device.ok(device.integrity().evaluate()).map((i) => i.code),
          unorderedEquals(['goal.archived_holds_money', 'goal.repairs_made_apart']),
        );
      }
      final emptied = Device.ok(devices.laptop.integrity().evaluate()).singleWhere(
        (i) => i.code == 'goal.archived_holds_money',
      );
      Device.ok(await emptied.actions.singleWhere((a) => a.code == 'withdraw_all').run());
      await apply(devices.phone, 'goal.repairs_made_apart');
      await devices.sync();
      // 800 - 800 - 500: one break, and nothing else to choose, so the two devices cannot alternate.
      for (final device in devices.both) {
        expect(await envelopeOf(device), -500);
        final issue = Device.ok(device.integrity().evaluate()).single;
        expect((issue.code, issue.facts['overshootMinor']), ('goal.repairs_made_apart', '500'));
        Device.ok(await issue.actions.single.run());
      }
      await devices.sync();
      for (final device in devices.both) {
        expect(await envelopeOf(device), 0);
        expect(Device.ok(device.store.goalAllocations.conflicts()), isEmpty);
        expect(Device.ok(device.integrity().evaluate()), isEmpty);
      }
    });

    // ADR-186: an undo takes out what the repairs put in twice, not what people added.
    test(
      'two deficits made good apart, each after a person added money there: the undo leaves what '
      'was added beyond the deficit',
      () async {
        await setUpLedger();
        final bike = await goal(laptop);
        Device.ok(await entry(laptop, allocate, 1000, target: bike));
        await devices.sync();
        for (final ledger in both()) {
          Device.ok(await entry(ledger, withdraw, 1000, source: bike));
        }
        await devices.sync();
        // At -1000, each adds 900 and has the last 100 made good: 1800 was added against 1000.
        for (final (device, ledger) in [(devices.laptop, laptop), (devices.phone, phone)]) {
          Device.ok(await entry(ledger, allocate, 900, target: bike));
          await apply(device, 'goal.envelope_below_zero');
        }
        await devices.sync();
        for (final device in devices.both) {
          expect(await envelopeOf(device), 1000);
          final issue = Device.ok(device.integrity().evaluate()).single;
          expect((issue.code, issue.facts['overshootMinor']), ('goal.repairs_made_apart', '200'));
          Device.ok(await issue.actions.single.run());
        }
        await devices.sync();
        for (final device in devices.both) {
          expect(await envelopeOf(device), 800);
          expect(Device.ok(device.store.goalAllocations.conflicts()), isEmpty);
          expect(Device.ok(device.integrity().evaluate()), isEmpty);
        }
      },
    );

    test(
      'a deficit made good on one device and the archived goal emptied on another: the undo leaves '
      'what a person added that was not taken out',
      () async {
        final three = await TwoDevices.create(withTablet: true);
        try {
          final [first, second, third] = [for (final d in three.all) Ledger(d.store, clock: tick)];
          Device.ok(
            await first.createAccount(
              wire.CreateAccountRequest(
                name: 'Wallet',
                type: wire.AccountType.ACCOUNT_TYPE_CASH,
                isActive: true,
                eligibleForGoals: true,
                balances: [wire.CurrencyBalance(currency: 'PLN', amountMinor: Int64(100000))],
              ),
            ),
          );
          final bike = await goal(first);
          Device.ok(await entry(first, allocate, 1000, target: bike));
          await three.sync();
          Device.ok(await entry(third, withdraw, 1000, source: bike));
          Device.ok(await third.archiveGoal(bike));
          Device.ok(await entry(first, withdraw, 800, source: bike));
          Device.ok(await entry(second, withdraw, 700, source: bike));
          for (final device in [three.laptop, three.phone, three.laptop]) {
            await device.syncNow();
          }
          Device.ok(await entry(first, allocate, 400, target: bike));
          await apply(three.laptop, 'goal.envelope_below_zero');
          Device.ok(await entry(second, allocate, 1700, target: bike));
          for (final device in [three.tablet!, three.phone]) {
            await device.syncNow();
          }
          expect(await envelopeOf(three.phone), 200);
          final emptied = Device.ok(three.phone.integrity().evaluate()).single;
          Device.ok(await emptied.actions.singleWhere((a) => a.code == 'withdraw_all').run());
          await three.sync();
          Device.ok(await first.reactivateGoal(bike));
          await three.sync();
          // 400 of the laptop's person, which nobody took out, and 100 that made good a deficit the
          // phone's 1700 had covered.
          for (final device in three.all) {
            expect(await envelopeOf(device), 500);
            final issue = Device.ok(device.integrity().evaluate()).single;
            expect((issue.code, issue.facts['overshootMinor']), ('goal.repairs_made_apart', '100'));
            Device.ok(await issue.actions.single.run());
          }
          await three.sync();
          for (final device in three.all) {
            expect(await envelopeOf(device), 400);
            expect(Device.ok(device.store.goalAllocations.conflicts()), isEmpty);
            expect(Device.ok(device.integrity().evaluate()), isEmpty);
          }
        } finally {
          await three.dispose();
        }
      },
    );

    test(
      'two undos made apart, one of two repairs and one of three: the deficit all the repairs had '
      'read is not forgotten, and no money appears',
      () async {
        final three = await TwoDevices.create(withTablet: true);
        try {
          final ledgers = [for (final d in three.all) Ledger(d.store, clock: tick)];
          Device.ok(
            await ledgers.first.createAccount(
              wire.CreateAccountRequest(
                name: 'Wallet',
                type: wire.AccountType.ACCOUNT_TYPE_CASH,
                isActive: true,
                eligibleForGoals: true,
                balances: [wire.CurrencyBalance(currency: 'PLN', amountMinor: Int64(100000))],
              ),
            ),
          );
          final bike = await goal(ledgers.first);
          Device.ok(await entry(ledgers.first, allocate, 1000, target: bike));
          await three.sync();
          Device.ok(await entry(ledgers[0], withdraw, 1000, source: bike));
          Device.ok(await entry(ledgers[1], withdraw, 1000, source: bike));
          await three.sync();
          for (final (i, own) in [10, 20, 900].indexed) {
            Device.ok(await entry(ledgers[i], allocate, own, target: bike));
            await apply(three.all[i], 'goal.envelope_below_zero');
          }
          for (final device in [three.laptop, three.phone, three.laptop]) {
            await device.syncNow();
          }
          await apply(three.laptop, 'goal.repairs_made_apart');
          for (final device in [three.tablet!, three.phone]) {
            await device.syncNow();
          }
          await apply(three.phone, 'goal.repairs_made_apart');
          await three.sync();
          // The people put in 1930 and took out 2000.
          for (final device in three.all) {
            final issue = Device.ok(device.integrity().evaluate()).single;
            expect(issue.code, 'goal.repairs_made_apart');
            Device.ok(await issue.actions.single.run());
          }
          await three.sync();
          for (final device in three.all) {
            expect(await envelopeOf(device), 0);
            expect(Device.ok(device.store.goalAllocations.conflicts()), isEmpty);
            expect(Device.ok(device.integrity().evaluate()), isEmpty);
          }
        } finally {
          await three.dispose();
        }
      },
    );

    // The goal's -1000 was made good twice by repairs. Emptying the archived goal takes out what the
    // repairs put in, so it must not count as having paid that deficit off.
    for (final (choice, codes) in [
      ('undone and kept', ['undo_overshoot']),
      ('emptied', ['withdraw_all']),
      ('undone, then emptied', ['undo_overshoot', 'withdraw_all']),
    ]) {
      test('an archived goal $choice on one device while another made the same deficit good: the '
          'deficit is not forgotten', () async {
        final three = await TwoDevices.create(withTablet: true);
        try {
          final ledgers = [for (final d in three.all) Ledger(d.store, clock: tick)];
          Device.ok(
            await ledgers.first.createAccount(
              wire.CreateAccountRequest(
                name: 'Wallet',
                type: wire.AccountType.ACCOUNT_TYPE_CASH,
                isActive: true,
                eligibleForGoals: true,
                balances: [wire.CurrencyBalance(currency: 'PLN', amountMinor: Int64(100000))],
              ),
            ),
          );
          final bike = await goal(ledgers.first);
          Device.ok(await entry(ledgers.first, allocate, 1000, target: bike));
          await three.sync();
          Device.ok(await entry(ledgers[0], withdraw, 1000, source: bike));
          Device.ok(await entry(ledgers[1], withdraw, 1000, source: bike));
          await three.sync();
          Device.ok(await entry(ledgers[1], allocate, 800, target: bike));
          await apply(three.phone, 'goal.envelope_below_zero');
          Device.ok(await entry(ledgers[1], allocate, 50, target: bike));
          Device.ok(await entry(ledgers[2], allocate, 400, target: bike));
          await apply(three.tablet!, 'goal.envelope_below_zero');
          await apply(three.laptop, 'goal.envelope_below_zero');
          Device.ok(await ledgers.first.archiveGoal(bike));
          for (final device in [three.laptop, three.phone]) {
            await device.syncNow();
          }
          for (final code in codes) {
            final actions = [
              for (final i in Device.ok(three.phone.integrity().evaluate())) ...i.actions,
            ];
            Device.ok(await actions.singleWhere((a) => a.code == code).run());
          }
          Device.ok(await ledgers[1].reactivateGoal(bike));
          await three.sync();
          for (final device in three.all) {
            await apply(device, 'goal.repairs_made_apart');
          }
          await three.sync();
          // 800, 50 and 400 went in against the -1000.
          for (final device in three.all) {
            expect(await envelopeOf(device), 250);
            expect(Device.ok(device.store.goalAllocations.conflicts()), isEmpty);
            expect(Device.ok(device.integrity().evaluate()), isEmpty);
          }
        } finally {
          await three.dispose();
        }
      });
    }

    for (final (choice, left) in [('kept', 50), ('emptied again', 0)]) {
      test(
        'a goal emptied, reopened, overdrawn and $choice while another device made the first deficit '
        'good: what was taken out first does not come back',
        () async {
          final three = await TwoDevices.create(withTablet: true);
          try {
            final [l, p, t] = [for (final d in three.all) Ledger(d.store, clock: tick)];
            Future<void> both() async {
              for (final device in [three.laptop, three.phone, three.laptop]) {
                await device.syncNow();
              }
            }

            Future<void> run(String code) async {
              final actions = [
                for (final i in Device.ok(three.phone.integrity().evaluate())) ...i.actions,
              ];
              Device.ok(await actions.singleWhere((a) => a.code == code).run());
            }

            Device.ok(
              await l.createAccount(
                wire.CreateAccountRequest(
                  name: 'Wallet',
                  type: wire.AccountType.ACCOUNT_TYPE_CASH,
                  isActive: true,
                  eligibleForGoals: true,
                  balances: [wire.CurrencyBalance(currency: 'PLN', amountMinor: Int64(100000))],
                ),
              ),
            );
            final bike = await goal(l);
            Device.ok(await entry(l, allocate, 1000, target: bike));
            await three.sync();
            Device.ok(await entry(l, withdraw, 1000, source: bike));
            Device.ok(await entry(p, withdraw, 1000, source: bike));
            await three.sync();
            Device.ok(await entry(t, allocate, 600, target: bike));
            await apply(three.tablet!, 'goal.envelope_below_zero');
            await apply(three.laptop, 'goal.envelope_below_zero');
            Device.ok(await l.archiveGoal(bike));
            Device.ok(await entry(p, allocate, 1500, target: bike));
            await both();
            await run('withdraw_all');
            Device.ok(await p.reactivateGoal(bike));
            Device.ok(await entry(p, allocate, 1000, target: bike));
            await both();
            Device.ok(await entry(l, withdraw, 1000, source: bike));
            Device.ok(await entry(p, withdraw, 800, source: bike));
            await both();
            await apply(three.phone, 'goal.envelope_below_zero');
            await both();
            Device.ok(await l.archiveGoal(bike));
            Device.ok(await entry(p, allocate, 50, target: bike));
            await both();
            if (left == 0) await run('withdraw_all');
            Device.ok(await p.reactivateGoal(bike));
            await three.sync();
            for (final device in three.all) {
              await apply(device, 'goal.repairs_made_apart');
            }
            await three.sync();
            for (final device in three.all) {
              expect(await envelopeOf(device), left);
              expect(Device.ok(device.store.goalAllocations.conflicts()), isEmpty);
              expect(Device.ok(device.integrity().evaluate()), isEmpty);
            }
          } finally {
            await three.dispose();
          }
        },
      );
    }

    // Which of the two 900 paid the deficit off cannot be told, so the undo keeps the one still there,
    // less what is left of the deficit (ADR-186, Consequence). That can be too much.
    test('a deficit made good on two devices, and money added and taken out again on a third: the undo '
        'keeps what the other person added', () async {
      final three = await TwoDevices.create(withTablet: true);
      try {
        final [l, p, t] = [for (final d in three.all) Ledger(d.store, clock: tick)];
        Device.ok(
          await l.createAccount(
            wire.CreateAccountRequest(
              name: 'Wallet',
              type: wire.AccountType.ACCOUNT_TYPE_CASH,
              isActive: true,
              eligibleForGoals: true,
              balances: [wire.CurrencyBalance(currency: 'PLN', amountMinor: Int64(100000))],
            ),
          ),
        );
        final bike = await goal(l);
        Device.ok(await entry(l, allocate, 1000, target: bike));
        await three.sync();
        Device.ok(await entry(l, withdraw, 1000, source: bike));
        Device.ok(await entry(p, withdraw, 1000, source: bike));
        await three.sync();
        Device.ok(await entry(t, allocate, 900, target: bike));
        await apply(three.tablet!, 'goal.envelope_below_zero');
        await apply(three.laptop, 'goal.envelope_below_zero');
        for (final device in [three.laptop, three.phone]) {
          await device.syncNow();
        }
        Device.ok(await entry(p, allocate, 900, target: bike));
        Device.ok(await l.archiveGoal(bike));
        for (final device in [three.laptop, three.phone]) {
          await device.syncNow();
        }
        final emptied = Device.ok(three.phone.integrity().evaluate()).single;
        Device.ok(await emptied.actions.singleWhere((a) => a.code == 'withdraw_all').run());
        Device.ok(await p.reactivateGoal(bike));
        await three.sync();
        for (final device in three.all) {
          await apply(device, 'goal.repairs_made_apart');
        }
        await three.sync();
        for (final device in three.all) {
          expect(await envelopeOf(device), 800);
          expect(Device.ok(device.integrity().evaluate()), isEmpty);
        }
      } finally {
        await three.dispose();
      }
    });

    test('an undo another device had not read is not taken for emptying the goal: what people added '
        'before it stays', () async {
      final three = await TwoDevices.create(withTablet: true);
      try {
        final ledgers = [for (final d in three.all) Ledger(d.store, clock: tick)];
        final [l, p, t] = ledgers;
        Device.ok(
          await l.createAccount(
            wire.CreateAccountRequest(
              name: 'Wallet',
              type: wire.AccountType.ACCOUNT_TYPE_CASH,
              isActive: true,
              eligibleForGoals: true,
              balances: [wire.CurrencyBalance(currency: 'PLN', amountMinor: Int64(100000))],
            ),
          ),
        );
        final bike = await goal(l);
        Device.ok(await entry(l, allocate, 1000, target: bike));
        await three.sync();
        Device.ok(await entry(l, withdraw, 1000, source: bike));
        Device.ok(await entry(p, withdraw, 1000, source: bike));
        await three.sync();
        Device.ok(await entry(t, allocate, 300, target: bike));
        await apply(three.tablet!, 'goal.envelope_below_zero');
        for (final (device, ledger) in [(three.laptop, l), (three.phone, p)]) {
          Device.ok(await entry(ledger, allocate, 900, target: bike));
          await apply(device, 'goal.envelope_below_zero');
        }
        for (final device in [three.laptop, three.phone, three.laptop]) {
          await device.syncNow();
        }
        await apply(three.laptop, 'goal.repairs_made_apart');
        expect(await envelopeOf(three.laptop), 800);
        await three.sync();
        for (final device in three.all) {
          await apply(device, 'goal.repairs_made_apart');
        }
        await three.sync();
        // 900, 900 and 300 went in against the -1000.
        for (final device in three.all) {
          expect(await envelopeOf(device), 1100);
          expect(Device.ok(device.integrity().evaluate()), isEmpty);
        }
      } finally {
        await three.dispose();
      }
    });

    test('after two deficits settled one after the other, only what came after the second is counted',
        () async {
      await setUpLedger();
      final bike = await goal(laptop);
      for (final (onLaptop, onPhone) in [(800, 700), (700, 600)]) {
        Device.ok(await entry(laptop, allocate, 1000, target: bike));
        await devices.sync();
        Device.ok(await entry(laptop, withdraw, onLaptop, source: bike));
        Device.ok(await entry(phone, withdraw, onPhone, source: bike));
        await devices.sync();
        await apply(devices.laptop, 'goal.envelope_below_zero');
        await devices.sync();
        expect(await envelopeOf(devices.phone), 0);
      }
      Device.ok(await entry(laptop, allocate, 1000, target: bike));
      await devices.sync();
      for (final ledger in both()) {
        Device.ok(await entry(ledger, withdraw, 1000, source: bike));
      }
      await devices.sync();
      for (final (device, ledger) in [(devices.laptop, laptop), (devices.phone, phone)]) {
        Device.ok(await entry(ledger, allocate, 900, target: bike));
        await apply(device, 'goal.envelope_below_zero');
      }
      await devices.sync();
      for (final device in devices.both) {
        await apply(device, 'goal.repairs_made_apart');
      }
      await devices.sync();
      for (final device in devices.both) {
        expect(await envelopeOf(device), 800);
        expect(Device.ok(device.integrity().evaluate()), isEmpty);
      }
    });

    test('an archived goal emptied on two devices, each with money added there: all of it stays out',
        () async {
      await setUpLedger();
      final bike = await goal(laptop);
      Device.ok(await entry(laptop, allocate, 100, target: bike));
      await devices.sync();
      for (final (device, own) in [(devices.laptop, 300), (devices.phone, 500)]) {
        await raw(device, AllocationKind.ALLOCATION_KIND_ALLOCATE, bike, own);
      }
      for (final device in devices.both) {
        // Archived while a stale answer said the goal was empty.
        final stored = Device.ok(device.store.goals.get(bike));
        Device.ok(
          await device.store.putGoal(
            stored.deepCopy()..status = GoalState.GOAL_STATE_ARCHIVED,
          ),
        );
        final issue = Device.ok(device.integrity().evaluate()).single;
        Device.ok(await issue.actions.singleWhere((a) => a.code == 'withdraw_all').run());
      }
      await devices.sync();
      // 100, 300 and 500 went in; 400 and 600 came out, the 100 twice.
      for (final device in devices.both) {
        expect(await envelopeOf(device), -100);
        await apply(device, 'goal.repairs_made_apart');
      }
      await devices.sync();
      for (final device in devices.both) {
        expect(await envelopeOf(device), 0);
        expect(Device.ok(device.store.goalAllocations.conflicts()), isEmpty);
        expect(Device.ok(device.integrity().evaluate()), isEmpty);
      }
    });

    test('money added after repairs made apart were settled stays when later ones are made apart: what '
        'was settled is not counted again', () async {
      await setUpLedger();
      final bike = await goal(laptop);
      Device.ok(await entry(laptop, allocate, 1000, target: bike));
      await devices.sync();
      Device.ok(await entry(laptop, withdraw, 800, source: bike));
      Device.ok(await entry(phone, withdraw, 700, source: bike));
      await devices.sync();
      await apply(devices.laptop, 'goal.envelope_below_zero');
      await devices.sync();
      // Settled at zero. 1000 more goes in and 800 and 700 out apart; 600 is added on each device
      // after that: less 500, 700 of it is the people's.
      Device.ok(await entry(laptop, allocate, 1000, target: bike));
      await devices.sync();
      Device.ok(await entry(laptop, withdraw, 800, source: bike));
      Device.ok(await entry(phone, withdraw, 700, source: bike));
      await devices.sync();
      for (final device in devices.both) {
        await raw(device, AllocationKind.ALLOCATION_KIND_ALLOCATE, bike, 400);
        await apply(device, 'goal.envelope_below_zero');
        await raw(device, AllocationKind.ALLOCATION_KIND_ALLOCATE, bike, 200);
      }
      await devices.sync();
      for (final device in devices.both) {
        expect(await envelopeOf(device), 900);
        await apply(device, 'goal.repairs_made_apart');
      }
      await devices.sync();
      for (final device in devices.both) {
        expect(await envelopeOf(device), 700);
        expect(Device.ok(device.integrity().evaluate()), isEmpty);
      }
    });

    test('money put into a goal archived meanwhile: reactivate it, or withdraw it', () async {
      await setUpLedger();
      final bike = await goal(laptop);
      final car = await goal(laptop);
      await devices.sync();
      Device.ok(await laptop.archiveGoal(bike));
      Device.ok(await laptop.archiveGoal(car));
      Device.ok(await entry(phone, allocate, 1200, target: bike));
      Device.ok(await entry(phone, allocate, 300, target: car));
      await devices.sync();
      for (final device in devices.both) {
        final issues = Device.ok(device.integrity().evaluate());
        expect(issues.map((i) => i.code), [
          'goal.archived_holds_money',
          'goal.archived_holds_money',
        ]);
      }
      final issues = Device.ok(devices.laptop.integrity().evaluate());
      IntegrityAction action(String goalId, String code) => issues
          .singleWhere((i) => i.recordId == goalId)
          .actions
          .singleWhere((a) => a.code == code);
      Device.ok(await action(bike, 'reactivate_goal').run());
      Device.ok(await action(car, 'withdraw_all').run());
      await devices.sync();
      for (final ledger in both()) {
        expect(Device.ok(await ledger.getGoal(bike)).status, wire.GoalStatus.GOAL_STATUS_ACTIVE);
        final envelopes = {
          for (final e in Device.ok(await ledger.listGoalEnvelopes()).envelopes)
            e.goalId: e.amountMinor.toInt(),
        };
        expect(envelopes, {bike: 1200, car: 0});
      }
      for (final device in devices.both) {
        expect(Device.ok(device.integrity().evaluate()), isEmpty);
      }
    });

    test('completed on one device and archived on the other: no money moves in or out', () async {
      await setUpLedger();
      final bike = await goal(laptop);
      Device.ok(await entry(laptop, allocate, 1000, target: bike));
      Device.ok(await entry(laptop, withdraw, 1000, source: bike));
      await devices.sync();
      Device.ok(await laptop.completeGoal(bike));
      Device.ok(await phone.archiveGoal(bike));
      await devices.sync();
      for (final ledger in both()) {
        // One side is archived: money neither goes in (not active) nor comes out (archived).
        expect(statusOf(await entry(ledger, allocate, 1, target: bike)), 409);
        // And its progress is nobody's agreed figure.
        final progress = Device.ok(await ledger.goalProgress(asOf: '2026-11-15'));
        expect(progress.value.goals, isEmpty);
        expect(progress.unsettled, {
          bike: [bike],
        });
      }
    });

    test('two targets for one goal: its progress is left out on both devices, and named', () async {
      await setUpLedger();
      final bike = await goal(laptop);
      final car = await goal(laptop, target: 9000);
      await devices.sync();
      Device.ok(
        await laptop.updateGoal(
          bike,
          wire.UpdateGoalRequest(name: 'Bike', targetAmountMinor: Int64(6000)),
        ),
      );
      Device.ok(
        await phone.updateGoal(
          bike,
          wire.UpdateGoalRequest(name: 'Bike', targetAmountMinor: Int64(7000)),
        ),
      );
      await devices.sync();
      for (final ledger in both()) {
        final progress = Device.ok(await ledger.goalProgress(asOf: '2026-11-15'));
        expect(progress.value.goals.map((g) => g.goalId), [car]);
        expect(progress.unsettled, {
          bike: [bike],
        });
      }
    });

    test('an eligibility two devices disagree about counts in no free money, and blocks an '
        'allocation in that currency', () async {
      final l = await setUpLedger();
      final bike = await goal(laptop);
      await devices.sync();
      wire.UpdateAccountRequest edit({required bool eligible}) => wire.UpdateAccountRequest(
        name: 'Wallet',
        type: wire.AccountType.ACCOUNT_TYPE_CASH,
        isActive: true,
        eligibleForGoals: eligible,
        balances: [wire.CurrencyBalance(currency: 'PLN', amountMinor: Int64(10000))],
      );
      // The laptop turns eligibility off; the phone turns it off and on again, offline: two
      // different last values of one field.
      Device.ok(await laptop.updateAccount(l.account, edit(eligible: false)));
      Device.ok(await phone.updateAccount(l.account, edit(eligible: false)));
      Device.ok(await phone.updateAccount(l.account, edit(eligible: true)));
      await devices.sync();
      for (final device in devices.both) {
        final conflict = Device.ok(device.store.accounts.conflictFor(l.account));
        expect(conflict?.fields, {Account().info_.byName['eligibleForGoals']!.tagNumber});
      }
      for (final ledger in both()) {
        final money = Device.ok(await ledger.freeMoney());
        expect(money.unsettled, {
          'PLN': [l.account],
        });
        expect(money.value.currencies.single.eligibleMinor, Int64.ZERO);
        expect(statusOf(await entry(ledger, allocate, 1, target: bike)), 409);
      }
    });

    test('a disputed spend on an eligible account leaves free money unsettled', () async {
      final l = await setUpLedger();
      final bike = await goal(laptop);
      final record = await spend(laptop, l, -1000);
      await devices.sync();
      wire.UpdateRecordRequest edit(int amount) => wire.UpdateRecordRequest(
        title: 'Bread',
        amountMinor: Int64(amount),
        date: '2026-11-02',
        categoryId: l.category,
        accountId: l.account,
        currency: 'PLN',
      );
      Device.ok(await laptop.updateRecord(record.id, edit(-2000)));
      Device.ok(await phone.updateRecord(record.id, edit(-3000)));
      await devices.sync();
      for (final ledger in both()) {
        final money = Device.ok(await ledger.freeMoney());
        expect(money.unsettled, {
          'PLN': [record.id],
        });
        expect(money.value.currencies.single.eligibleMinor, Int64(10000));
        expect(statusOf(await entry(ledger, allocate, 1, target: bike)), 409);
      }
    });
  });
}
