// ADR-201: a record deleted and written again under its old id, while another device still holds
// what the delete removed (jZenDev/jZen#390). Two encrypted stores synced through ZenFolderCloud.
// Before the fix the other device's value won in silence, old or new. An imported record is in
// import_two_devices_test. Synthetic data only.
import 'package:fixnum/fixnum.dart';
import 'package:prudent_local_store/prudent_local_store.dart';
import 'package:prudent_proto/generated/prudent/v1/plans.pb.dart' as wire;
import 'package:test/test.dart';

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
  tearDown(() => devices.dispose());

  test(
    'an account and a category made again by a repair keep nothing of the deleted ones',
    () async {
      final account = Device.ok(
        await laptop.putAccount(Fixtures.account(laptop)..eligibleForGoals = true),
      );
      final opening = Fixtures.currency(account.id, 'PLN')..openingMinor = Int64(10000);
      Device.ok(await laptop.putAccountCurrency(opening));
      final category = Device.ok(
        await laptop.putCategory(
          Category(id: laptop.newId(), title: 'Food', description: 'old', iconKey: 'food'),
        ),
      );
      Device.ok(
        await laptop.putRecord(
          Fixtures.record(laptop, accountId: account.id)..categoryId = category.id,
        ),
      );
      await devices.sync();
      Device.ok(await laptop.deleteAccountCurrency(DerivedIds.accountCurrency(account.id, 'PLN')));
      Device.ok(await laptop.deleteAccount(account.id));
      Device.ok(await laptop.deleteCategory(category.id));
      for (final code in ['recreate_account', 'recreate_category']) {
        final issue = Device.ok(devices.laptop.integrity().evaluate())
            .firstWhere((issue) => issue.actions.any((a) => a.code == code));
        Device.ok(await issue.actions.firstWhere((a) => a.code == code).run('Again'));
      }
      await devices.sync();

      for (final device in devices.both) {
        final madeAccount = Device.ok(device.store.accounts.get(account.id));
        expect(
          (madeAccount.name, madeAccount.eligibleForGoals),
          ('Again', false),
          reason: device.name,
        );
        final madeCategory = Device.ok(device.store.categories.get(category.id));
        expect(
          (madeCategory.title, madeCategory.description, madeCategory.iconKey),
          ('Again', '', ''),
          reason: device.name,
        );
      }
    },
  );

  group('a currency dropped and added again at zero', () {
    late Account account;
    late String id;

    setUp(() async {
      account = Device.ok(await laptop.putAccount(Fixtures.account(laptop)));
      id = DerivedIds.accountCurrency(account.id, 'EUR');
      final eur = Fixtures.currency(account.id, 'EUR')..openingMinor = Int64(10000);
      Device.ok(await laptop.putAccountCurrency(eur));
      await devices.sync();
      Device.ok(await laptop.deleteAccountCurrency(id));
      Device.ok(
        await laptop.putAccountCurrency(
          Fixtures.currency(account.id, 'EUR')..openingMinor = Int64.ZERO,
        ),
      );
    });

    Future<AccountBalances> balances(Device device) async =>
        Device.ok(await Ledger(device.store).accountBalances(account.id));

    test('stays at zero', () async {
      await devices.sync();
      for (final device in devices.both) {
        final shown = await balances(device);
        expect(shown.minor['EUR'], 0, reason: device.name);
        expect(shown.unsettled, isEmpty, reason: device.name);
      }
    });

    test('is asked about when the other device changed its opening amount meanwhile', () async {
      final edited = Device.ok(phone.accountCurrencies.get(id)).deepCopy();
      Device.ok(await phone.putAccountCurrency(edited..openingMinor = Int64(15000)));
      await devices.sync();
      for (final device in devices.both) {
        final shown = await balances(device);
        expect(shown.minor['EUR'], 0, reason: device.name);
        expect(shown.unsettled, [id], reason: device.name);
        expect(Device.ok(device.store.accountCurrencies.conflicts()).single.id, id);
      }
    });
  });

  group('an occurrence', () {
    late PlanLedger onLaptop;
    late PlanLedger onPhone;
    late String id;

    setUp(() async {
      onLaptop = PlanLedger(laptop);
      onPhone = PlanLedger(phone);
      final world = await planWorld(Ledger(laptop));
      final plan = Device.ok(
        await onLaptop.createPlan(
          planRequest(world, reminder: wire.Reminder(enabled: true, leadDays: 7)),
        ),
      );
      id = Device.ok(await onLaptop.occurrenceOf(plan.id, '2026-11-20', asOf: noon)).id;
    });

    test('whose skip was taken back is not skipped again once its reminder is read', () async {
      Device.ok(await onLaptop.skip(id, asOf: noon));
      await devices.sync();
      Device.ok(await onLaptop.restore(id, asOf: noon));
      Device.ok(await onLaptop.markRead(id, asOf: noon));
      await devices.sync();
      for (final device in devices.both) {
        expect(Device.ok(device.store.occurrences.get(id)).skipped, isFalse, reason: device.name);
        expect(Device.ok(device.store.occurrences.conflicts()), isEmpty, reason: device.name);
      }
    });

    // The one question here that nobody's choice explains: the laptop said nothing about the skip.
    test('marked unread and read again is asked about when the other device skipped it', () async {
      Device.ok(await onLaptop.markRead(id, asOf: noon));
      await devices.sync();
      Device.ok(await onLaptop.markUnread(id, asOf: noon));
      Device.ok(await onLaptop.markRead(id, asOf: noon));
      Device.ok(await onPhone.skip(id, asOf: noon));
      await devices.sync();
      final skipped = OccurrenceState().info_.byName['skipped']!.tagNumber;
      for (final device in devices.both) {
        final conflict = Device.ok(device.store.occurrences.conflicts()).single;
        expect(conflict.id, id, reason: device.name);
        expect(conflict.fields, {skipped}, reason: device.name);
      }
    });
  });
}
