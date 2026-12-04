// A repair offered before another device settled the issue is refused inside the write (ADR-149,
// jlogicsoftware/prudent#337), on two real encrypted stores synced through jZen's ZenFolderCloud.
//
// Each test: both devices hold the issue; the person on the phone has it open (its actions were
// built from what the phone held then); the laptop settles it and the two sync; the phone then
// picks. The pick must be refused, in the store's write turn, and leave the laptop's settlement
// as it is. ADR-146 and ADR-148 hold the repairs that remove one of a group of corrections or resets.
import 'package:fixnum/fixnum.dart';
import 'package:prudent_local_store/prudent_local_store.dart';
import 'package:prudent_proto/generated/prudent/v1/plans.pb.dart' as wire;
import 'package:test/test.dart';
import 'package:zen_core/zen_core.dart';

import 'support/plan_fixtures.dart';
import 'support/two_devices.dart';

void main() {
  late TwoDevices devices;
  late PrudentLocalStore laptop;
  late PrudentLocalStore phone;
  setUp(() async {
    devices = await TwoDevices.create();
    laptop = devices.laptop.store;
    phone = devices.phone.store;
  });
  tearDown(() async => devices.dispose());

  List<IntegrityIssue> issuesOn(Device device) => Device.ok(device.integrity().evaluate());

  IntegrityIssue issue(List<IntegrityIssue> from, String code) =>
      from.firstWhere((i) => i.code == code, orElse: () => fail('no $code in $from'));

  IntegrityAction action(IntegrityIssue issue, String code) =>
      issue.actions.firstWhere((a) => a.code == code, orElse: () => fail('no $code in $issue'));

  /// Runs [code] of [from]'s issue [issueCode] on [device]'s own store, as the person does.
  Future<void> settle(
    Device device,
    List<IntegrityIssue> from,
    String issueCode,
    String code, [
    String? input,
  ]) async {
    final result = await action(issue(from, issueCode), code).run(input);
    expect(result.isSuccess, isTrue, reason: '$code: ${result.errorOrNull?.message}');
    expect(device.name, isNotEmpty);
  }

  Future<void> expectRefused(
    List<IntegrityIssue> stale,
    String issueCode,
    String code, {
    String? input,
    String reason = IntegrityRefusals.issueGone,
  }) async {
    final result = await action(issue(stale, issueCode), code).run(input);
    expect(result.errorOrNull, isNotNull, reason: '$code went through');
    expect(result.errorOrNull?.internalData?['code'], reason, reason: result.errorOrNull?.message);
  }

  group('an occurrence skipped on one device and paid on the other', () {
    late ({({String account, String category}) world, wire.Plan plan, String occurrence}) s;
    late String confirming;

    setUp(() async {
      final ledger = Ledger(laptop);
      final plans = PlanLedger(laptop);
      final world = await planWorld(ledger);
      final plan = Device.ok(await plans.createPlan(planRequest(world)));
      await devices.sync();
      final occurrence = Device.ok(await plans.occurrenceOf(plan.id, '2026-11-20', asOf: noon));
      s = (world: world, plan: plan, occurrence: occurrence.id);
      Device.ok(await plans.skip(s.occurrence, asOf: noon));
      Device.ok(
        await PlanLedger(phone).confirm(s.occurrence, wire.ConfirmOccurrenceRequest(), asOf: noon),
      );
      await devices.sync();
      confirming = DerivedIds.confirmation(s.occurrence);
      expect(issuesOn(devices.phone).map((i) => i.code), ['occurrence.skipped_and_paid']);
    });

    test(
      'the skip was taken back: deleting the payment is refused, and the payment stays',
      () async {
        final stale = issuesOn(devices.phone);
        await settle(
          devices.laptop,
          issuesOn(devices.laptop),
          'occurrence.skipped_and_paid',
          'clear_skip',
        );
        await devices.sync();

        await expectRefused(stale, 'occurrence.skipped_and_paid', 'delete_record');
        expect(phone.records.get(confirming).isSuccess, isTrue);
        expect(Device.ok(phone.occurrences.get(s.occurrence)).skipped, isFalse);
      },
    );

    test('the payment was deleted: taking back the skip is refused, and the skip stays', () async {
      final stale = issuesOn(devices.phone);
      await settle(
        devices.laptop,
        issuesOn(devices.laptop),
        'occurrence.skipped_and_paid',
        'delete_record',
      );
      await devices.sync();

      await expectRefused(stale, 'occurrence.skipped_and_paid', 'clear_skip');
      expect(Device.ok(phone.occurrences.get(s.occurrence)).skipped, isTrue);
      expect(phone.records.get(confirming).errorOrNull, isA<ZenNotFoundError>());
    });

    test('the skip was taken back on both: a second clear is refused too', () async {
      final stale = issuesOn(devices.phone);
      await settle(
        devices.laptop,
        issuesOn(devices.laptop),
        'occurrence.skipped_and_paid',
        'clear_skip',
      );
      await devices.sync();

      await expectRefused(stale, 'occurrence.skipped_and_paid', 'clear_skip');
    });
  });

  test(
    'two accounts with one number: once one is cleared elsewhere, clearing the other is refused',
    () async {
      const number = 'PL00000000000000000000000004';
      final a = Device.ok(
        await laptop.putAccount(Fixtures.account(laptop)..accountNumber = number),
      );
      final b = Device.ok(
        await phone.putAccount(Fixtures.account(phone, name: 'Bank')..accountNumber = number),
      );
      await devices.sync();
      final stale = issuesOn(devices.phone);
      await settle(
        devices.laptop,
        issuesOn(devices.laptop),
        'account.number_duplicate',
        'clear_account_number',
        a.id,
      );
      await devices.sync();

      await expectRefused(
        stale,
        'account.number_duplicate',
        'clear_account_number',
        input: b.id,
        reason: IntegrityRefusals.groupGone,
      );
      expect(Device.ok(phone.accounts.get(b.id)).accountNumber, number);
      expect(issuesOn(devices.phone), isEmpty);
    },
  );

  group('a reference to what was deleted, then brought back on another device', () {
    late Account account;
    late Category category;
    late Record record;

    setUp(() async {
      account = Device.ok(await laptop.putAccount(Fixtures.account(laptop)));
      Device.ok(await laptop.putAccountCurrency(Fixtures.currency(account.id, 'PLN')));
      category = Device.ok(await laptop.putCategory(Fixtures.category(laptop)));
      record = Device.ok(
        await laptop.putRecord(
          Fixtures.record(laptop, accountId: account.id, categoryId: category.id),
        ),
      );
      await devices.sync();
    });

    test(
      'a record on a deleted account: delete and move are refused after the account is back',
      () async {
        final other = Device.ok(await laptop.putAccount(Fixtures.account(laptop, name: 'Bank')));
        Device.ok(await laptop.putAccountCurrency(Fixtures.currency(other.id, 'PLN')));
        Device.ok(await laptop.deleteAccount(account.id));
        await devices.sync();
        final stale = issuesOn(devices.phone);
        final onLaptop = issuesOn(devices.laptop);
        await settle(
          devices.laptop,
          onLaptop,
          'reference.record_account_missing',
          'recreate_account',
          'Wallet',
        );
        await devices.sync();

        await expectRefused(stale, 'reference.record_account_missing', 'delete_record');
        await expectRefused(
          stale,
          'reference.record_account_missing',
          'move_to_account',
          input: other.id,
        );
        expect(Device.ok(phone.records.get(record.id)).posting.accountId, account.id);
      },
    );

    test(
      'a record deleted on the other device: delete and move say so, not "does not exist"',
      () async {
        final other = Device.ok(await laptop.putAccount(Fixtures.account(laptop, name: 'Bank')));
        Device.ok(await laptop.putAccountCurrency(Fixtures.currency(other.id, 'PLN')));
        Device.ok(await laptop.deleteAccount(account.id));
        await devices.sync();
        final stale = issuesOn(devices.phone);
        Device.ok(await laptop.deleteRecord(record.id));
        await devices.sync();
        expect(phone.records.get(record.id).errorOrNull, isA<ZenNotFoundError>());

        await expectRefused(stale, 'reference.record_account_missing', 'delete_record');
        await expectRefused(
          stale,
          'reference.record_account_missing',
          'move_to_account',
          input: other.id,
        );
      },
    );

    test('re-creating an account nothing names any more is refused', () async {
      Device.ok(await laptop.deleteAccount(account.id));
      await devices.sync();
      final stale = issuesOn(devices.phone);
      final names = stale
          .where((i) => i.facts['accountId'] == account.id)
          .map((i) => (i.collection, i.recordId))
          .toList();
      expect(names, isNotEmpty);
      for (final (collection, id) in names) {
        Device.ok(
          collection == 'records'
              ? await laptop.deleteRecord(id)
              : await laptop.deleteAccountCurrency(id),
        );
      }
      await devices.sync();
      expect(issuesOn(devices.phone).where((i) => i.facts['accountId'] == account.id), isEmpty);

      final issueOf = stale.firstWhere((i) => i.facts['accountId'] == account.id);
      final result = await action(issueOf, 'recreate_account').run('Wallet');
      expect(result.errorOrNull?.internalData?['code'], IntegrityRefusals.issueGone);
      expect(phone.accounts.get(account.id).errorOrNull, isA<ZenNotFoundError>());
    });

    test(
      'a record under a deleted category: delete and move are refused after it is back',
      () async {
        final bakery = Device.ok(
          await laptop.putCategory(Fixtures.category(laptop, title: 'Bakery')),
        );
        Device.ok(await laptop.deleteCategory(category.id));
        await devices.sync();
        final stale = issuesOn(devices.phone);
        await settle(
          devices.laptop,
          issuesOn(devices.laptop),
          'reference.record_category_missing',
          'recreate_category',
          'Groceries',
        );
        await devices.sync();

        await expectRefused(stale, 'reference.record_category_missing', 'delete_record');
        await expectRefused(
          stale,
          'reference.record_category_missing',
          'move_to_category',
          input: bakery.id,
        );
        expect(Device.ok(phone.records.get(record.id)).categoryId, category.id);
      },
    );

    test(
      'a transfer, a currency and a plan on a deleted account are kept once it is back',
      () async {
        final bank = Device.ok(await laptop.putAccount(Fixtures.account(laptop, name: 'Bank')));
        Device.ok(await laptop.putAccountCurrency(Fixtures.currency(bank.id, 'PLN')));
        final transfer = Device.ok(
          await laptop.addTransfer(
            Transfer(
              id: laptop.newId(),
              title: 'Top up',
              date: '2026-11-03',
              source: Posting(accountId: account.id, currency: 'PLN', amountMinor: Int64(100)),
              destination: Posting(accountId: bank.id, currency: 'PLN', amountMinor: Int64(100)),
            ),
          ),
        );
        final plan = Device.ok(
          await laptop.putPlan(
            Plan(
              id: laptop.newId(),
              title: 'Rent',
              posting: Posting(accountId: bank.id, currency: 'PLN', amountMinor: Int64(-90000)),
              categoryId: category.id,
            ),
          ),
        );
        await devices.sync();
        Device.ok(await laptop.deleteAccount(bank.id));
        await devices.sync();
        final stale = issuesOn(devices.phone);
        final onLaptop = issuesOn(devices.laptop);
        await settle(
          devices.laptop,
          onLaptop,
          'reference.plan_account_missing',
          'recreate_account',
          'Bank',
        );
        await devices.sync();

        await expectRefused(stale, 'reference.transfer_account_missing', 'delete_transfer');
        await expectRefused(stale, 'reference.currency_account_missing', 'delete_account_currency');
        await expectRefused(stale, 'reference.plan_account_missing', 'delete_plan');
        expect(phone.transfers.get(transfer.id).isSuccess, isTrue);
        expect(phone.plans.get(plan.id).isSuccess, isTrue);
        expect(
          phone.accountCurrencies.get(DerivedIds.accountCurrency(bank.id, 'PLN')).isSuccess,
          isTrue,
        );
      },
    );

    test('a plan and a budget under a deleted category are kept once it is back', () async {
      final plan = Device.ok(
        await laptop.putPlan(
          Plan(
            id: laptop.newId(),
            title: 'Rent',
            posting: Posting(accountId: account.id, currency: 'PLN', amountMinor: Int64(-90000)),
            categoryId: category.id,
          ),
        ),
      );
      final budget = Device.ok(
        await laptop.putBudget(
          Budget(
            id: DerivedIds.budget(category.id, '2026-11', 'PLN'),
            categoryId: category.id,
            month: '2026-11',
            currency: 'PLN',
            amountMinor: Int64(100),
          ),
        ),
      );
      Device.ok(await laptop.deleteCategory(category.id));
      await devices.sync();
      final stale = issuesOn(devices.phone);
      await settle(
        devices.laptop,
        issuesOn(devices.laptop),
        'reference.plan_category_missing',
        'recreate_category',
        'Groceries',
      );
      await devices.sync();

      await expectRefused(stale, 'reference.plan_category_missing', 'delete_plan');
      await expectRefused(stale, 'reference.budget_category_missing', 'delete_budget');
      expect(phone.plans.get(plan.id).isSuccess, isTrue);
      expect(phone.budgets.get(budget.id).isSuccess, isTrue);
    });
  });

  // The chosen target is checked inside the write too (ADR-153, jlogicsoftware/prudent#318): the
  // person picks an account or a category from candidates built when the prompt opened, and another
  // device (or this one) may have deleted it, archived it or narrowed its direction since.
  group('a repair whose chosen target went away while the prompt was open', () {
    late Account account;
    late Category category;
    late Record record;
    late Plan plan;
    late Account bank;
    late Account cash;
    late Category bakery;
    late Category dairy;

    setUp(() async {
      account = Device.ok(await laptop.putAccount(Fixtures.account(laptop)));
      Device.ok(await laptop.putAccountCurrency(Fixtures.currency(account.id, 'PLN')));
      bank = Device.ok(await laptop.putAccount(Fixtures.account(laptop, name: 'Bank')));
      Device.ok(await laptop.putAccountCurrency(Fixtures.currency(bank.id, 'PLN')));
      cash = Device.ok(await laptop.putAccount(Fixtures.account(laptop, name: 'Cash')));
      Device.ok(await laptop.putAccountCurrency(Fixtures.currency(cash.id, 'PLN')));
      category = Device.ok(await laptop.putCategory(Fixtures.category(laptop)));
      bakery = Device.ok(await laptop.putCategory(Fixtures.category(laptop, title: 'Bakery')));
      dairy = Device.ok(await laptop.putCategory(Fixtures.category(laptop, title: 'Dairy')));
      record = Device.ok(
        await laptop.putRecord(
          Fixtures.record(laptop, accountId: account.id, categoryId: category.id),
        ),
      );
      plan = Device.ok(
        await laptop.putPlan(
          Plan(
            id: laptop.newId(),
            title: 'Rent',
            posting: Posting(accountId: account.id, currency: 'PLN', amountMinor: Int64(-90000)),
            categoryId: category.id,
          ),
        ),
      );
      await devices.sync();
    });

    /// What can happen to a chosen target between the prompt opening and the pick.
    final accountDamage = <String, Future<void> Function(PrudentLocalStore, Account)>{
      'deleted': (store, a) async => Device.ok(await store.deleteAccount(a.id)),
      'deactivated': (store, a) async =>
          Device.ok(await store.putAccount(a.deepCopy()..active = false)),
    };
    final categoryDamage = <String, Future<void> Function(PrudentLocalStore, Category)>{
      'deleted': (store, c) async => Device.ok(await store.deleteCategory(c.id)),
      'archived': (store, c) async =>
          Device.ok(await store.putCategory(c.deepCopy()..archived = true)),
      'made income-only (the amount is spending)': (store, c) async => Device.ok(
        await store.putCategory(c.deepCopy()..kind = CategoryDirection.CATEGORY_DIRECTION_INCOME),
      ),
    };

    for (final MapEntry(key: what, value: damage) in accountDamage.entries) {
      test('a record moved to an account $what meanwhile is refused', () async {
        Device.ok(await laptop.deleteAccount(account.id));
        await devices.sync();
        final stale = issuesOn(devices.phone);
        await damage(laptop, bank);
        await devices.sync();

        await expectRefused(
          stale,
          'reference.record_account_missing',
          'move_to_account',
          input: bank.id,
          reason: IntegrityRefusals.targetGone,
        );
        expect(Device.ok(phone.records.get(record.id)).posting.accountId, account.id);
      });

      test('a plan moved to an account $what meanwhile is refused', () async {
        Device.ok(await laptop.deleteAccount(account.id));
        await devices.sync();
        final stale = issuesOn(devices.phone);
        await damage(laptop, bank);
        await devices.sync();

        await expectRefused(
          stale,
          'reference.plan_account_missing',
          'move_to_account',
          input: bank.id,
          reason: IntegrityRefusals.targetGone,
        );
        expect(Device.ok(phone.plans.get(plan.id)).posting.accountId, account.id);
      });
    }

    for (final MapEntry(key: what, value: damage) in categoryDamage.entries) {
      test('a record filed under a category $what meanwhile is refused', () async {
        Device.ok(await laptop.deleteCategory(category.id));
        await devices.sync();
        final stale = issuesOn(devices.phone);
        await damage(laptop, bakery);
        await devices.sync();

        await expectRefused(
          stale,
          'reference.record_category_missing',
          'move_to_category',
          input: bakery.id,
          reason: IntegrityRefusals.targetGone,
        );
        expect(Device.ok(phone.records.get(record.id)).categoryId, category.id);
      });

      test('a plan filed under a category $what meanwhile is refused', () async {
        Device.ok(await laptop.deleteCategory(category.id));
        await devices.sync();
        final stale = issuesOn(devices.phone);
        await damage(laptop, bakery);
        await devices.sync();

        await expectRefused(
          stale,
          'reference.plan_category_missing',
          'move_to_category',
          input: bakery.id,
          reason: IntegrityRefusals.targetGone,
        );
        expect(Device.ok(phone.plans.get(plan.id)).categoryId, category.id);
      });
    }

    test(
      'the sign repair of a record is refused the same way when its candidate is deleted',
      () async {
        Device.ok(
          await laptop.putCategory(
            category.deepCopy()..kind = CategoryDirection.CATEGORY_DIRECTION_INCOME,
          ),
        );
        await devices.sync();
        final stale = issuesOn(devices.phone);
        Device.ok(await laptop.deleteCategory(bakery.id));
        await devices.sync();

        await expectRefused(
          stale,
          'category.kind_refuses_sign',
          'move_to_category',
          input: bakery.id,
          reason: IntegrityRefusals.targetGone,
        );
        expect(Device.ok(phone.records.get(record.id)).categoryId, category.id);
      },
    );

    test(
      'a candidate that is still there is still taken, so the check does not over-refuse',
      () async {
        Device.ok(await laptop.deleteAccount(account.id));
        Device.ok(await laptop.deleteCategory(category.id));
        await devices.sync();
        final stale = issuesOn(devices.phone);
        Device.ok(await laptop.deleteAccount(bank.id));
        Device.ok(await laptop.deleteCategory(bakery.id));
        await devices.sync();

        await settle(
          devices.phone,
          stale,
          'reference.record_account_missing',
          'move_to_account',
          cash.id,
        );
        await settle(
          devices.phone,
          stale,
          'reference.plan_category_missing',
          'move_to_category',
          dairy.id,
        );
        expect(Device.ok(phone.records.get(record.id)).posting.accountId, cash.id);
        expect(Device.ok(phone.plans.get(plan.id)).categoryId, dairy.id);
      },
    );
  });

  group('money in a currency its account does not hold', () {
    test(
      'once another device gave the account the currency, deleting the record is refused',
      () async {
        final account = Device.ok(await laptop.putAccount(Fixtures.account(laptop)));
        Device.ok(await laptop.putAccountCurrency(Fixtures.currency(account.id, 'PLN')));
        final eur = Device.ok(
          await laptop.putRecord(Fixtures.record(laptop, accountId: account.id, currency: 'EUR')),
        );
        final transfer = Device.ok(
          await laptop.addTransfer(
            Transfer(
              id: laptop.newId(),
              title: 'Top up',
              date: '2026-11-03',
              source: Posting(accountId: account.id, currency: 'EUR', amountMinor: Int64(100)),
              destination: Posting(accountId: account.id, currency: 'PLN', amountMinor: Int64(100)),
            ),
          ),
        );
        await devices.sync();
        final stale = issuesOn(devices.phone);
        await settle(
          devices.laptop,
          issuesOn(devices.laptop),
          'currency.record_not_held',
          'add_currency',
        );
        await devices.sync();

        await expectRefused(stale, 'currency.record_not_held', 'delete_record');
        await expectRefused(stale, 'currency.transfer_not_held', 'delete_transfer');
        expect(phone.records.get(eur.id).isSuccess, isTrue);
        expect(phone.transfers.get(transfer.id).isSuccess, isTrue);
      },
    );

    test('once another device deleted the account, adding the currency is refused', () async {
      final account = Device.ok(await laptop.putAccount(Fixtures.account(laptop)));
      Device.ok(await laptop.putAccountCurrency(Fixtures.currency(account.id, 'PLN')));
      final eur = Device.ok(
        await laptop.putRecord(Fixtures.record(laptop, accountId: account.id, currency: 'EUR')),
      );
      await devices.sync();
      final stale = issuesOn(devices.phone);
      Device.ok(await laptop.deleteRecord(eur.id));
      Device.ok(await laptop.deleteAccountCurrency(DerivedIds.accountCurrency(account.id, 'PLN')));
      Device.ok(await laptop.deleteAccount(account.id));
      await devices.sync();

      await expectRefused(stale, 'currency.record_not_held', 'add_currency');
      expect(
        phone.accountCurrencies.get(DerivedIds.accountCurrency(account.id, 'EUR')).errorOrNull,
        isA<ZenNotFoundError>(),
      );
    });
  });

  test(
    'a category that took both directions elsewhere: the move and a second change are refused',
    () async {
      final account = Device.ok(await laptop.putAccount(Fixtures.account(laptop)));
      Device.ok(await laptop.putAccountCurrency(Fixtures.currency(account.id, 'PLN')));
      final expenses = Device.ok(await laptop.putCategory(Fixtures.category(laptop)));
      final other = Device.ok(
        await laptop.putCategory(
          Fixtures.category(
            laptop,
            title: 'Salary',
            kind: CategoryDirection.CATEGORY_DIRECTION_INCOME,
          ),
        ),
      );
      final income = Device.ok(
        await laptop.putRecord(
          Fixtures.record(laptop, accountId: account.id, amount: 500, categoryId: expenses.id),
        ),
      );
      await devices.sync();
      final stale = issuesOn(devices.phone);
      await settle(
        devices.laptop,
        issuesOn(devices.laptop),
        'category.kind_refuses_sign',
        'category_takes_both',
      );
      await devices.sync();

      await expectRefused(stale, 'category.kind_refuses_sign', 'move_to_category', input: other.id);
      await expectRefused(stale, 'category.kind_refuses_sign', 'category_takes_both');
      expect(Device.ok(phone.records.get(income.id)).categoryId, expenses.id);
    },
  );

  group('a default account that was deleted', () {
    late Account gone;
    late Account bank;

    setUp(() async {
      gone = Device.ok(await laptop.putAccount(Fixtures.account(laptop)));
      bank = Device.ok(await laptop.putAccount(Fixtures.account(laptop, name: 'Bank')));
      Device.ok(
        await laptop.putSettings(
          Settings(id: DerivedIds.settings, mainCurrency: 'PLN', defaultAccountId: gone.id),
        ),
      );
      await devices.sync();
      Device.ok(await laptop.deleteAccount(gone.id));
      await devices.sync();
    });

    test('a default chosen elsewhere is not cleared, nor chosen over', () async {
      final stale = issuesOn(devices.phone);
      await settle(
        devices.laptop,
        issuesOn(devices.laptop),
        'reference.default_account_missing',
        'choose_default_account',
        bank.id,
      );
      await devices.sync();

      await expectRefused(stale, 'reference.default_account_missing', 'clear_default_account');
      await expectRefused(
        stale,
        'reference.default_account_missing',
        'choose_default_account',
        input: bank.id,
      );
      expect(Device.ok(phone.settings.get(DerivedIds.settings)).defaultAccountId, bank.id);
    });

    test('an account brought back elsewhere is not left without its default', () async {
      final stale = issuesOn(devices.phone);
      await settle(
        devices.laptop,
        issuesOn(devices.laptop),
        'reference.default_account_missing',
        'clear_default_account',
      );
      Device.ok(await laptop.putAccount(Account(id: gone.id, name: 'Back', active: true)));
      Device.ok(
        await laptop.putSettings(
          Settings(id: DerivedIds.settings, mainCurrency: 'PLN', defaultAccountId: gone.id),
        ),
      );
      await devices.sync();

      await expectRefused(stale, 'reference.default_account_missing', 'clear_default_account');
      expect(Device.ok(phone.settings.get(DerivedIds.settings)).defaultAccountId, gone.id);
    });
  });
}
