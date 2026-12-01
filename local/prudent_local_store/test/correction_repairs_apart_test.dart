// Correction repairs made on devices that have not heard of each other (ADR-148), on real encrypted
// stores synced through jZen's ZenFolderCloud.
//
// "Delete one correction" is refused once no other of the group is left (ADR-146), but a device can
// only refuse over what it holds. Two devices that each delete a different correction before either
// hears of the other both pass, and without more the merge leaves none: the balance goes back to the
// uncorrected one and nothing says so. So the delete also writes on every correction it keeps, and
// jZen's delete-against-edit conflict asks the person about each one both kept and deleted.
import 'package:fixnum/fixnum.dart';
import 'package:prudent_local_store/prudent_local_store.dart';
import 'package:prudent_proto/generated/prudent/v1/accounts.pb.dart' as wire;
import 'package:prudent_proto/generated/prudent/v1/records.pb.dart' as wire;
import 'package:test/test.dart';
import 'package:zen_core/zen_core.dart';

import 'support/two_devices.dart';

void main() {
  late TwoDevices devices;
  late String account;

  Future<void> open({bool withTablet = false}) async {
    devices = await TwoDevices.create(withTablet: withTablet);
    // An account holding PLN 100.00.
    account = Device.ok(
      await Ledger(devices.laptop.store).createAccount(
        wire.CreateAccountRequest(
          name: 'Wallet',
          type: wire.AccountType.ACCOUNT_TYPE_CASH,
          balances: [wire.CurrencyBalance(currency: 'PLN', amountMinor: Int64(10000))],
        ),
      ),
    ).value.id;
    await devices.sync();
  }

  tearDown(() async => devices.dispose());

  Future<String> correct(Device on, int target) async => Device.ok(
    await Ledger(on.store).createCorrection(
      wire.CreateCorrectionRequest(
        accountId: account,
        currency: 'PLN',
        balanceMinor: Int64(target),
        date: '2026-11-05',
      ),
    ),
  ).id;

  IntegrityIssue madeApart(Device on) => Device.ok(
    on.integrity().evaluate(),
  ).singleWhere((i) => i.code == 'correction.made_apart');

  Future<ZenResult<Object?>> pick(IntegrityIssue issue, String code, String id) =>
      issue.actions.singleWhere((a) => a.code == code).run(id);

  Future<void> delete(Device on, String id) async =>
      Device.ok(await pick(madeApart(on), 'delete_correction', id));

  /// The corrections [on] holds that are neither deleted nor waiting for the person.
  Set<String> settled(Device on) {
    final disputed = {for (final c in Device.ok(on.store.records.conflicts())) c.id};
    return {
      for (final r in Device.ok(on.store.records.list()))
        if (r.hasCorrection() && !disputed.contains(r.id)) r.id,
    };
  }

  /// Every device asks about exactly [ids], each a delete against an edit.
  void expectAsked(Set<String> ids) {
    for (final device in devices.all) {
      final conflicts = Device.ok(device.store.records.conflicts());
      expect({for (final c in conflicts) c.id}, ids, reason: device.name);
      expect(conflicts.every((c) => c.isDeleteConflict), isTrue, reason: device.name);
    }
  }

  Future<AccountBalances> figures(Device on) async =>
      Device.ok(await Ledger(on.store).accountBalances(account));

  test('each device deletes the other correction: both are asked about, neither is lost '
      'quietly, and the person settles them', () async {
    await open();
    final mine = await correct(devices.laptop, 9000);
    final theirs = await correct(devices.phone, 9500);
    await devices.sync();

    // Offline: the laptop keeps its own, the phone keeps its own.
    await delete(devices.laptop, theirs);
    await delete(devices.phone, mine);
    await devices.sync();

    expectAsked({mine, theirs});
    for (final device in devices.both) {
      final f = await figures(device);
      expect(f.minor, {'PLN': 10000}, reason: device.name);
      expect(f.unsettled.toSet(), {mine, theirs}, reason: device.name);
    }

    // The person keeps the laptop's count and leaves the phone's deleted.
    final records = devices.phone.store.records;
    final conflicts = {for (final c in Device.ok(records.conflicts())) c.id: c};
    final kept = conflicts[mine]!.sides.firstWhere((s) => !s.isDelete).value;
    Device.ok(await records.resolve(mine, kept));
    Device.ok(await records.resolve(theirs, null));
    await devices.sync();

    for (final device in devices.both) {
      expect(Device.ok(device.store.records.conflicts()), isEmpty);
      expect(settled(device), {mine});
      expect((await figures(device)).minor, {'PLN': 9000});
      expect(Device.ok(device.integrity().evaluate()), isEmpty);
    }
  });

  test('a repair on a correction that is waiting to be settled is refused with its code', () async {
    await open();
    final mine = await correct(devices.laptop, 9000);
    final theirs = await correct(devices.phone, 9500);
    await devices.sync();
    await delete(devices.laptop, theirs);
    await delete(devices.phone, mine);
    await devices.sync();

    final issue = madeApart(devices.laptop);
    for (final code in ['delete_correction', 'correct_to_target']) {
      final refused = await pick(issue, code, mine);
      expect(refused.errorOrNull, isA<ZenConflictError>(), reason: code);
      expect(
        refused.errorOrNull?.internalData?['code'],
        IntegrityRefusals.unsettled,
        reason: code,
      );
    }
    expectAsked({mine, theirs});
  });

  test('the same correction deleted on both devices asks nothing', () async {
    await open();
    final mine = await correct(devices.laptop, 9000);
    final theirs = await correct(devices.phone, 9500);
    await devices.sync();
    await delete(devices.laptop, theirs);
    await delete(devices.phone, theirs);
    await devices.sync();

    expectAsked({});
    for (final device in devices.both) {
      expect(settled(device), {mine});
      expect((await figures(device)).minor, {'PLN': 9000});
      expect(Device.ok(device.integrity().evaluate()), isEmpty);
    }
  });

  test('a correction an earlier repair already kept is still protected by the next one', () async {
    await open();
    // Two on the laptop (the second saw the first) and one on the phone: one group of three.
    final first = await correct(devices.laptop, 9000);
    final second = await correct(devices.laptop, 8000);
    final other = await correct(devices.phone, 9500);
    await devices.sync();
    // Round one, seen everywhere: `first` and `other` are kept once already.
    await delete(devices.laptop, second);
    await devices.sync();
    expectAsked({});

    // Round two, offline: each keeps the one the other deletes.
    await delete(devices.laptop, other);
    await delete(devices.phone, first);
    await devices.sync();

    expectAsked({first, other});
  });

  test('three devices that each delete a different correction: all three are asked about', () async {
    await open(withTablet: true);
    final a = await correct(devices.laptop, 9000);
    final b = await correct(devices.phone, 9500);
    final c = await correct(devices.tablet!, 9700);
    await devices.sync();
    await delete(devices.laptop, a);
    await delete(devices.phone, b);
    await delete(devices.tablet!, c);
    await devices.sync();

    expectAsked({a, b, c});
  });

  // The price of asking the store: it knows "kept here, deleted there", not whether another
  // correction of the group survived.
  test('of three, two devices delete different ones: those two are asked about although the third '
      'stays', () async {
    await open(withTablet: true);
    final a = await correct(devices.laptop, 9000);
    final b = await correct(devices.phone, 9500);
    final c = await correct(devices.tablet!, 9700);
    await devices.sync();
    await delete(devices.laptop, a);
    await delete(devices.phone, b);
    await devices.sync();

    expectAsked({a, b});
    for (final device in devices.all) {
      expect(settled(device), {c});
    }
  });

  test('a replacement on one device against a delete on the other asks about the correction the '
      'delete kept', () async {
    await open();
    final mine = await correct(devices.laptop, 9000);
    final theirs = await correct(devices.phone, 9500);
    await devices.sync();
    Device.ok(await pick(madeApart(devices.laptop), 'correct_to_target', mine));
    await delete(devices.phone, theirs);
    await devices.sync();

    expectAsked({mine});
    for (final device in devices.both) {
      expect(settled(device), hasLength(1), reason: 'the replacement');
      expect((await figures(device)).minor, {'PLN': 9000});
    }
  });
}
