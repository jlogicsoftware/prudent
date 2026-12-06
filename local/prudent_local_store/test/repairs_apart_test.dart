// Two repairs picked offline on devices that have not heard of each other (ADR-157,
// jlogicsoftware/prudent#339), on real encrypted stores synced through jZen's ZenFolderCloud.
//
// ADR-149 refuses a repair whose issue another device settled, over what the device holds. Two
// devices that each pick before either hears of the other both pass, and without more the merge
// deleted the payment and cleared the skip of one occurrence, or left no account with a number.
import 'package:fixnum/fixnum.dart';
import 'package:prudent_local_store/prudent_local_store.dart';
import 'package:prudent_proto/generated/prudent/v1/accounts.pb.dart' as wire;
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
  tearDown(() async => devices.dispose());

  List<IntegrityIssue> issuesOn(Device device) =>
      Device.ok(device.integrity().evaluate());

  Future<void> pick(
    Device device,
    String issueCode,
    String code, [
    String? input,
  ]) async {
    final issue = issuesOn(device).firstWhere(
      (i) => i.code == issueCode,
      orElse: () =>
          fail('${device.name} has no $issueCode: ${issuesOn(device)}'),
    );
    final result = await issue.actions
        .firstWhere((a) => a.code == code)
        .run(input);
    expect(
      result.isSuccess,
      isTrue,
      reason: '$code: ${result.errorOrNull?.message}',
    );
  }

  group('an occurrence skipped on one device and paid on the other', () {
    late String occurrence;
    late String confirming;

    setUp(() async {
      final ledger = Ledger(laptop);
      final plans = PlanLedger(laptop);
      final world = await planWorld(ledger);
      final plan = Device.ok(await plans.createPlan(planRequest(world)));
      await devices.sync();
      occurrence = Device.ok(
        await plans.occurrenceOf(plan.id, '2026-11-20', asOf: noon),
      ).id;
      Device.ok(await plans.skip(occurrence, asOf: noon));
      Device.ok(
        await PlanLedger(phone)
            .confirm(occurrence, wire.ConfirmOccurrenceRequest(), asOf: noon),
      );
      await devices.sync();
      confirming = DerivedIds.confirmation(occurrence);
      expect(issuesOn(devices.phone).map((i) => i.code), [
        'occurrence.skipped_and_paid',
      ]);
    });

    test('taking the skip back on one and deleting the payment on the other asks about the '
        'payment; it is not lost', () async {
      // Offline: the laptop keeps the payment, the phone keeps the skip.
      await pick(devices.laptop, 'occurrence.skipped_and_paid', 'clear_skip');
      await pick(devices.phone, 'occurrence.skipped_and_paid', 'delete_record');
      await devices.sync();

      for (final device in devices.both) {
        final conflicts = Device.ok(device.store.records.conflicts());
        expect(
          {for (final c in conflicts) c.id},
          {confirming},
          reason: device.name,
        );
        expect(conflicts.single.isDeleteConflict, isTrue, reason: device.name);
      }

      // The person keeps the payment.
      final kept = Device.ok(phone.records.conflicts()).single.sides
          .firstWhere((s) => !s.isDelete)
          .value;
      Device.ok(await phone.records.resolve(confirming, kept));
      await devices.sync();

      for (final device in devices.both) {
        expect(
          Device.ok(device.store.records.conflicts()),
          isEmpty,
          reason: device.name,
        );
        expect(
          device.store.records.get(confirming).isSuccess,
          isTrue,
          reason: device.name,
        );
        expect(
          Device.ok(device.store.occurrences.get(occurrence)).skipped,
          isFalse,
        );
        expect(issuesOn(device), isEmpty, reason: device.name);
      }
    });

    test('the same pick on both devices is not a question', () async {
      await pick(devices.laptop, 'occurrence.skipped_and_paid', 'clear_skip');
      await pick(devices.phone, 'occurrence.skipped_and_paid', 'clear_skip');
      await devices.sync();

      for (final device in devices.both) {
        expect(
          Device.ok(device.store.records.conflicts()),
          isEmpty,
          reason: device.name,
        );
        expect(
          device.store.records.get(confirming).isSuccess,
          isTrue,
          reason: device.name,
        );
        expect(issuesOn(device), isEmpty, reason: device.name);
      }
    });

    test('the payment is in conflict: taking the skip back is refused by a code, and nothing is '
        'written', () async {
      // Each device edits the payment's title on its own; the sync leaves it in conflict.
      Device.ok(
        await laptop.putRecord(
          Device.ok(laptop.records.get(confirming)).deepCopy()..title = 'A',
        ),
      );
      Device.ok(
        await phone.putRecord(
          Device.ok(phone.records.get(confirming)).deepCopy()..title = 'B',
        ),
      );
      await devices.sync();

      for (final device in devices.both) {
        expect(Device.ok(device.store.records.conflicts()).map((c) => c.id), [
          confirming,
        ], reason: device.name);
        final issue = issuesOn(device)
            .firstWhere((i) => i.code == 'occurrence.skipped_and_paid');
        final result = await issue.actions
            .firstWhere((a) => a.code == 'clear_skip')
            .run();
        final error = result.errorOrNull;
        expect(error, isNotNull, reason: device.name);
        // A code the screen words, never the store's own sentence (ADR-147).
        expect(
          error!.internalData?['code'],
          IntegrityRefusals.paymentUnsettled,
          reason: device.name,
        );
        expect(
          Device.ok(device.store.occurrences.get(occurrence)).skipped,
          isTrue,
        );
        expect(Device.ok(device.store.records.conflicts()).map((c) => c.id), [
          confirming,
        ], reason: device.name);
      }
    });

    test('the skip itself is in conflict: taking it back is refused by a code, and nothing is '
        'written', () async {
      // Both devices hold a read time; apart, the laptop marks the reminder unread and the phone
      // moves the read time earlier, which `earliest` leaves as a question against a cleared one.
      OccurrenceState state(PrudentLocalStore store) =>
          Device.ok(store.occurrences.get(occurrence));
      Device.ok(
        await laptop.putOccurrenceState(
          state(laptop).deepCopy()..reminderReadAtMs = Int64(2000),
        ),
      );
      await devices.sync();
      Device.ok(
        await laptop.putOccurrenceState(
          state(laptop).deepCopy()..clearReminderReadAtMs(),
        ),
      );
      Device.ok(
        await phone.putOccurrenceState(
          state(phone).deepCopy()..reminderReadAtMs = Int64(1000),
        ),
      );
      await devices.sync();

      for (final device in devices.both) {
        expect(
          Device.ok(device.store.occurrences.conflicts()).map((c) => c.id),
          [occurrence],
          reason: device.name,
        );
        final issue = issuesOn(device)
            .firstWhere((i) => i.code == 'occurrence.skipped_and_paid');
        final result = await issue.actions
            .firstWhere((a) => a.code == 'clear_skip')
            .run();
        expect(
          result.errorOrNull?.internalData?['code'],
          IntegrityRefusals.paymentUnsettled,
          reason: device.name,
        );
        expect(Device.ok(device.store.records.get(confirming)).id, confirming);
      }
    });

    test('deleting the payment on both devices is not a question', () async {
      await pick(
        devices.laptop,
        'occurrence.skipped_and_paid',
        'delete_record',
      );
      await pick(devices.phone, 'occurrence.skipped_and_paid', 'delete_record');
      await devices.sync();

      for (final device in devices.both) {
        expect(
          Device.ok(device.store.records.conflicts()),
          isEmpty,
          reason: device.name,
        );
        expect(
          Device.ok(device.store.occurrences.get(occurrence)).skipped,
          isTrue,
        );
        expect(issuesOn(device), isEmpty, reason: device.name);
      }
    });
  });

  group('two accounts with one number', () {
    const number = 'PL00000000000000000000000006';
    late Account a;
    late Account b;

    setUp(() async {
      a = Device.ok(
        await laptop.putAccount(
          Fixtures.account(laptop)..accountNumber = number,
        ),
      );
      b = Device.ok(
        await phone.putAccount(
          Fixtures.account(phone, name: 'Bank')..accountNumber = number,
        ),
      );
      await devices.sync();
    });

    List<String> holders(Device device) => [
      for (final id in [a.id, b.id])
        if (Device.ok(device.store.accounts.get(id)).accountNumber == number)
          id,
    ];

    test('each device clears a different account: the person is told, and can restore the '
        'number', () async {
      // Offline: the laptop keeps A and clears B, the phone keeps B and clears A.
      await pick(
        devices.laptop,
        'account.number_duplicate',
        'clear_account_number',
        b.id,
      );
      await pick(
        devices.phone,
        'account.number_duplicate',
        'clear_account_number',
        a.id,
      );
      await devices.sync();

      for (final device in devices.both) {
        expect(holders(device), isEmpty, reason: device.name);
        expect(issuesOn(device).map((i) => i.code), [
          'account.number_lost',
        ], reason: device.name);
        final issue = issuesOn(device).single;
        // No number reaches an issue's id or facts.
        expect('${issue.id} ${issue.facts}', isNot(contains(number)));
      }

      await pick(
        devices.laptop,
        'account.number_lost',
        'restore_account_number',
        a.id,
      );
      await devices.sync();

      for (final device in devices.both) {
        expect(holders(device), [a.id], reason: device.name);
        expect(issuesOn(device), isEmpty, reason: device.name);
      }
    });

    test('each device clears a different account: the person can let the number go', () async {
      await pick(
        devices.laptop,
        'account.number_duplicate',
        'clear_account_number',
        b.id,
      );
      await pick(
        devices.phone,
        'account.number_duplicate',
        'clear_account_number',
        a.id,
      );
      await devices.sync();

      await pick(devices.phone, 'account.number_lost', 'forget_account_number');
      await devices.sync();

      for (final device in devices.both) {
        expect(holders(device), isEmpty, reason: device.name);
        expect(issuesOn(device), isEmpty, reason: device.name);
      }
    });

    test(
      'one clear, synced: the number is held and nothing is raised',
      () async {
        await pick(
          devices.laptop,
          'account.number_duplicate',
          'clear_account_number',
          b.id,
        );
        await devices.sync();

        for (final device in devices.both) {
          expect(holders(device), [a.id], reason: device.name);
          expect(issuesOn(device), isEmpty, reason: device.name);
        }
      },
    );

    test('the one that kept the number is changed on purpose afterwards: nothing is raised', () async {
      await pick(
        devices.laptop,
        'account.number_duplicate',
        'clear_account_number',
        b.id,
      );
      await devices.sync();
      Device.ok(
        await phone.putAccount(
          Device.ok(phone.accounts.get(a.id)).deepCopy()..clearAccountNumber(),
        ),
      );
      await devices.sync();

      for (final device in devices.both) {
        expect(holders(device), isEmpty, reason: device.name);
        expect(issuesOn(device), isEmpty, reason: device.name);
      }
    });
  });

  group('a number no account holds, then an edit of an account that carries its trace', () {
    wire.CreateAccountRequest create(String name) => wire.CreateAccountRequest(
      name: name,
      type: wire.AccountType.ACCOUNT_TYPE_CASH,
      accountNumber: '61109010140000000000000000',
      balances: [
        wire.CurrencyBalance(currency: 'PLN', amountMinor: Int64(100)),
      ],
    );

    test('renaming it keeps the issue, because the trace stays', () async {
      final a = Device.ok(await Ledger(laptop).createAccount(create('Wallet')))
          .value;
      final b = Device.ok(await Ledger(phone).createAccount(create('Bank')))
          .value;
      await devices.sync();
      await pick(
        devices.laptop,
        'account.number_duplicate',
        'clear_account_number',
        b.id,
      );
      await pick(
        devices.phone,
        'account.number_duplicate',
        'clear_account_number',
        a.id,
      );
      await devices.sync();
      expect(issuesOn(devices.phone).map((i) => i.code), [
        'account.number_lost',
      ]);

      // The person renames the account on the phone: nothing about the number changes.
      final current = Device.ok(await Ledger(phone).getAccount(a.id)).value;
      Device.ok(
        await Ledger(phone).updateAccount(
          a.id,
          wire.UpdateAccountRequest(
            name: 'Wallet renamed',
            type: current.type,
            isActive: current.isActive,
            balances: [
              wire.CurrencyBalance(currency: 'PLN', amountMinor: Int64(100)),
            ],
          ),
        ),
      );
      await devices.sync();

      for (final device in devices.both) {
        expect(issuesOn(device).map((i) => i.code), [
          'account.number_lost',
        ], reason: device.name);
      }
    });

    /// Gives the account [id] the number [to] through the ledger on [device], as the person does.
    Future<void> giveNumber(Device device, String id, String to) async {
      final current = Device.ok(await Ledger(device.store).getAccount(id))
          .value;
      Device.ok(
        await Ledger(device.store).updateAccount(
          id,
          wire.UpdateAccountRequest(
            name: current.name,
            type: current.type,
            isActive: current.isActive,
            accountNumber: to,
            balances: [
              wire.CurrencyBalance(currency: 'PLN', amountMinor: Int64(100)),
            ],
          ),
        ),
      );
    }

    const other = '61109010140000000000000001';

    IntegrityAction restoreOn(Device device) =>
        issuesOn(device)
            .firstWhere((i) => i.code == 'account.number_lost')
            .actions
            .firstWhere((a) => a.code == 'restore_account_number');

    test('giving a traced account another number on purpose still tells the person, and the '
        'restore is offered only to the account with no number', () async {
      final a = Device.ok(await Ledger(laptop).createAccount(create('Wallet')))
          .value;
      final b = Device.ok(await Ledger(phone).createAccount(create('Bank')))
          .value;
      await devices.sync();
      await pick(
        devices.laptop,
        'account.number_duplicate',
        'clear_account_number',
        b.id,
      );
      await pick(
        devices.phone,
        'account.number_duplicate',
        'clear_account_number',
        a.id,
      );
      await devices.sync();

      await giveNumber(devices.phone, a.id, other);
      await devices.sync();

      for (final device in devices.both) {
        expect(
          Device.ok(device.store.accounts.get(a.id)).clearedAccountNumber,
          isNotEmpty,
          reason: device.name,
        );
        expect(issuesOn(device).map((i) => i.code), [
          'account.number_lost',
        ], reason: device.name);
        expect(restoreOn(device).choices, [b.id], reason: device.name);
      }

      await pick(
        devices.laptop,
        'account.number_lost',
        'restore_account_number',
        b.id,
      );
      await devices.sync();

      // The restore leaves no trace on either account, so nothing is raised again.
      for (final device in devices.both) {
        for (final id in [a.id, b.id]) {
          expect(
            Device.ok(device.store.accounts.get(id)).clearedAccountNumber,
            isEmpty,
            reason: '${device.name} $id',
          );
        }
        expect(Device.ok(device.store.accounts.get(a.id)).accountNumber, other);
        expect(issuesOn(device), isEmpty, reason: device.name);
      }
    });

    test('one device clears A and then gives it a number of its own while the other, offline, '
        'clears B: the person is told', () async {
      final a = Device.ok(await Ledger(laptop).createAccount(create('Wallet')))
          .value;
      final b = Device.ok(await Ledger(phone).createAccount(create('Bank')))
          .value;
      await devices.sync();

      // The laptop clears the number from A and gives A another; the phone, which has heard of
      // neither, clears it from B.
      await pick(
        devices.laptop,
        'account.number_duplicate',
        'clear_account_number',
        a.id,
      );
      await giveNumber(devices.laptop, a.id, other);
      await pick(
        devices.phone,
        'account.number_duplicate',
        'clear_account_number',
        b.id,
      );
      await devices.sync();

      for (final device in devices.both) {
        expect(
          [
            for (final id in [a.id, b.id])
              Device.ok(device.store.accounts.get(id)).accountNumber,
          ],
          [other, ''],
          reason: device.name,
        );
        expect(issuesOn(device).map((i) => i.code), [
          'account.number_lost',
        ], reason: device.name);
        expect(restoreOn(device).choices, [b.id], reason: device.name);
      }

      await pick(devices.phone, 'account.number_lost', 'forget_account_number');
      await devices.sync();
      for (final device in devices.both) {
        for (final id in [a.id, b.id]) {
          expect(
            Device.ok(device.store.accounts.get(id)).clearedAccountNumber,
            isEmpty,
          );
        }
        expect(issuesOn(device), isEmpty, reason: device.name);
      }
    });

    test('each traced account is given a number of its own: nobody is waiting, so nothing is '
        'raised', () async {
      final a = Device.ok(await Ledger(laptop).createAccount(create('Wallet')))
          .value;
      final b = Device.ok(await Ledger(phone).createAccount(create('Bank')))
          .value;
      await devices.sync();
      await pick(
        devices.laptop,
        'account.number_duplicate',
        'clear_account_number',
        a.id,
      );
      await pick(
        devices.phone,
        'account.number_duplicate',
        'clear_account_number',
        b.id,
      );
      await devices.sync();
      await giveNumber(devices.laptop, a.id, other);
      await giveNumber(devices.laptop, b.id, '61109010140000000000000002');
      await devices.sync();

      for (final device in devices.both) {
        expect(issuesOn(device), isEmpty, reason: device.name);
      }
    });
  });
}
