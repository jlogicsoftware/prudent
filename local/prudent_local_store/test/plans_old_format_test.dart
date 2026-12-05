// A plan written before ADR-125 (jZen `139fcd6`, jZenDev/jZen#255) reads the same afterwards
// (jlogicsoftware/prudent#278, the nit of #272 about ADR-125).
//
// Before that pin a nested message's bytes were stored as the writer encoded them. Since it, a
// plain scalar at its default inside `Plan.reminder` is left out of the group's bytes, and
// `StorePolicies.planExplicitNested` keeps `lead_days` (where 0 is a value). A device that already
// holds a plan therefore holds bytes the new code would not write: here, a group that spells out
// `enabled = false`. Such a record must read as the same plan, keep a lead of 0, and must not turn
// the first unrelated edit into a conflict with a device that has not changed.
//
// The old record is built by hand, as the JSON payload a transport carries (jZen's
// `encodePayload`: `{format, record: {c, i, f: {<field>: [{v, a, t, p}]}, n}}`, `p` the field's
// bytes in base64) and handed to `ZenStore.receive`, the one door a record from outside comes in
// by. Nothing is mocked and no private API is reached.
import 'dart:convert';
import 'dart:typed_data';

import 'package:fixnum/fixnum.dart';
import 'package:prudent_local_store/prudent_local_store.dart';
import 'package:test/test.dart';
import 'package:zen_store/zen_store.dart';

import 'support/two_devices.dart';

/// `Plan.reminder` as a pre-ADR-125 writer spelt it. The store keeps a field's bytes whole, key and length
/// included (`42 04` is field 8, four bytes): `enabled = false` written out (`08 00`) beside a lead of two
/// days (`10 02`). The new encoding is `42 02 10 02`.
final Uint8List explicitFalseGroup = Uint8List.fromList([0x42, 0x04, 0x08, 0x00, 0x10, 0x02]);

/// The same, for a lead of 0 with the reminder on: `42 04 08 01 10 00`. The new encoding is identical, which
/// is the point: a lead of 0 is a value and must survive.
final Uint8List leadZeroGroup = Uint8List.fromList([0x42, 0x04, 0x08, 0x01, 0x10, 0x00]);

Plan newPlan(PrudentLocalStore store, ReminderSetting reminder) => Plan(
  id: store.newId(),
  title: 'Rent',
  posting: Posting(accountId: 'acc', currency: 'PLN', amountMinor: Int64(-90000)),
  categoryId: 'cat',
  schedule: Schedule(
    frequency: Frequency.FREQUENCY_MONTHLY,
    interval: 1,
    startDate: '2026-11-01',
    timeZone: 'Europe/Warsaw',
  ),
  reminder: reminder,
);

/// [author]'s record of [plan], as a transport would carry it, with `reminder`'s bytes replaced by
/// [reminderBytes]. [expectNew] is what the current code wrote there, so the fixture can be seen to
/// be a different spelling (or, for a lead of 0, the same one).
IncomingFixture oldFormat(
  Device author,
  Plan plan,
  Uint8List reminderBytes, {
  required List<int> expectNew,
}) {
  final name = 'plans:${plan.id}';
  final outgoing = author.zen.outgoing(name)!;
  final json = jsonDecode(utf8.decode(outgoing.payload)) as Map<String, Object?>;
  final fields = (json['record']! as Map<String, Object?>)['f']! as Map<String, Object?>;
  final tag = plan.info_.byName['reminder']!.tagNumber;
  final version = (fields['$tag']! as List<Object?>).single! as Map<String, Object?>;
  expect(
    base64Decode(version['p']! as String),
    expectNew,
    reason: 'the current code no longer writes the group this fixture is compared with',
  );
  version['p'] = base64Encode(reminderBytes);
  return IncomingFixture(
    plan.id,
    ZenIncomingRecord(name, Uint8List.fromList(utf8.encode(jsonEncode(json))), null),
  );
}

/// [plan] with its reminder cleared: the rest of a plan must read exactly as the current code wrote it. The
/// reminder is compared by what it says (`enabled`, `leadDays`), because Dart's `==` and `writeToBuffer`
/// tell a field parsed as an explicit `false` from one never set, which proto3 does not.
Plan withoutReminder(Plan plan) => plan.deepCopy()..clearReminder();

final class IncomingFixture {
  final String id;
  final ZenIncomingRecord record;

  const IncomingFixture(this.id, this.record);
}

Future<void> deliver(Device device, IncomingFixture fixture) async {
  final report = Device.ok(await device.zen.receive([fixture.record]));
  expect(report.problems, isEmpty, reason: '${device.name} could not read the old record');
  expect(report.conflicts, 0);
}

void main() {
  late TwoDevices devices;
  setUp(() async => devices = await TwoDevices.create(withTablet: true));
  tearDown(() async => devices.dispose());

  // The tablet only writes the record the old way; it is never synced, so the laptop and the phone
  // hold it only as it was delivered to them.
  Device authorOf() => devices.tablet!;

  test('a group that spells out a default reads as the same reminder', () async {
    final author = authorOf();
    final written = Device.ok(
      await author.store.putPlan(newPlan(author.store, ReminderSetting(leadDays: 2))),
    );
    final fixture = oldFormat(author, written, explicitFalseGroup, expectNew: [0x42, 0x02, 0x10, 0x02]);
    await deliver(devices.laptop, fixture);

    final read = Device.ok(devices.laptop.store.plans.get(fixture.id));
    expect(read.reminder.enabled, isFalse);
    expect(read.reminder.hasLeadDays(), isTrue);
    expect(read.reminder.leadDays, 2);
    expect(withoutReminder(read), withoutReminder(written));
  });

  test('a lead of 0 in an old group is a value, not an unset lead', () async {
    final author = authorOf();
    final written = Device.ok(
      await author.store.putPlan(
        newPlan(author.store, ReminderSetting(enabled: true, leadDays: 0)),
      ),
    );
    final fixture = oldFormat(author, written, leadZeroGroup, expectNew: leadZeroGroup);
    await deliver(devices.laptop, fixture);

    final read = Device.ok(devices.laptop.store.plans.get(fixture.id));
    expect(read.reminder.enabled, isTrue);
    expect(read.reminder.hasLeadDays(), isTrue, reason: 'a lead of 0 days was lost');
    expect(read.reminder.leadDays, 0);
    expect(withoutReminder(read), withoutReminder(written));
  });

  test('an edit beside an old group does not conflict with an edit of the reminder', () async {
    // Both devices hold the old record. The laptop edits the title and writes the plan back whole;
    // the phone moves the lead to five days. If the laptop's write versioned the reminder group again
    // in the new spelling, the two would be concurrent writes of different bytes: one conflict on the
    // group. jZen leaves a stored field that means what the value says as it is (`reconcile`).
    final author = authorOf();
    final written = Device.ok(
      await author.store.putPlan(newPlan(author.store, ReminderSetting(leadDays: 2))),
    );
    final fixture = oldFormat(author, written, explicitFalseGroup, expectNew: [0x42, 0x02, 0x10, 0x02]);
    await deliver(devices.laptop, fixture);
    await deliver(devices.phone, fixture);

    final onLaptop = Device.ok(devices.laptop.store.plans.get(fixture.id)).deepCopy()
      ..title = 'Rent, new landlord';
    Device.ok(await devices.laptop.store.putPlan(onLaptop));
    final onPhone = Device.ok(devices.phone.store.plans.get(fixture.id)).deepCopy()
      ..reminder = ReminderSetting(leadDays: 5);
    Device.ok(await devices.phone.store.putPlan(onPhone));

    await devices.sync();
    for (final device in devices.both) {
      expect(device.zen.conflictCount, 0, reason: 'conflicts on ${device.name}');
      final read = Device.ok(device.store.plans.get(fixture.id));
      expect(read.title, 'Rent, new landlord', reason: device.name);
      expect(read.reminder.leadDays, 5, reason: device.name);
    }
  });
}
