// The data copy carries what Local stores about an occurrence — a skipped date, a reminder-read mark
// and the confirmation of a date — and Move my data in reads it back (ADR-164, jlogicsoftware/prudent#288).
// Two real devices: the phone makes the ledger, the laptop is the empty store the copy moves into.
import 'dart:convert';

import 'package:fixnum/fixnum.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prudent_local_client/repository/local_data_export.dart';
import 'package:prudent_local_store/prudent_local_store.dart'
    show
        DerivedIds,
        IntegrityRunner,
        MoveIn,
        MoveInRefused,
        MovedIn,
        OccurrenceState,
        PlanLedger,
        PrudentLocalStore;
import 'package:prudent_proto/generated/prudent/v1/plans.pb.dart';
import 'package:prudent_proto/generated/prudent/v1/privacy.pb.dart';

import 'support/ledger_setup.dart';
import 'support/two_local_devices.dart';

void main() {
  late TwoLocalDevices devices;
  // The device clock of every call: noon on the 16th, so the 10th to the 15th are past and the 16th
  // is today, in Warsaw too.
  final asOf = DateTime.utc(2026, 11, 16, 12);

  setUp(() async => devices = await TwoLocalDevices.create());
  tearDown(() async => devices.dispose());

  /// A daily plan with a reminder from the 10th, so every date to the 16th is a reminder due.
  Future<String> dailyPlan(Books books) async {
    final plan = ok(
      await devices.phone.plans.createPlan(
        CreatePlanRequest(
          title: 'Coffee',
          amountMinor: Int64(-900),
          currency: 'PLN',
          accountId: books.account,
          categoryId: books.category,
          recurrence: Recurrence(
            frequency: RecurrenceFrequency.RECURRENCE_FREQUENCY_DAILY,
            interval: 1,
            startDate: '2026-11-10',
            timeZone: 'Europe/Warsaw',
          ),
          reminder: Reminder(enabled: true, leadDays: 0),
        ),
      ),
    );
    return plan.id;
  }

  String occurrence(String plan, String date) => DerivedIds.occurrence(plan, date);

  Future<DataExport> copyOfPhone() async => ok(
    await LocalDataExport(now: () => asOf).build(
      devices.phone.ledger,
      devices.phone.plans,
    ),
  );

  test('a skip, a read mark and a confirmation are in the copy as the server lists occurrences', () async {
    final books = await openBooks(devices.phone.ledger);
    final plan = await dailyPlan(books);
    final plans = devices.phone.plans;
    ok(await plans.skip(occurrence(plan, '2026-11-10'), asOf: asOf));
    ok(await plans.markRead(occurrence(plan, '2026-11-11'), asOf: asOf));
    ok(
      await plans.confirm(
        occurrence(plan, '2026-11-12'),
        ConfirmOccurrenceRequest(),
        asOf: asOf,
      ),
    );
    // Read, then skipped: one stored state with both parts.
    ok(await plans.markRead(occurrence(plan, '2026-11-13'), asOf: asOf));
    ok(await plans.skip(occurrence(plan, '2026-11-13'), asOf: asOf));

    final copy = await copyOfPhone();
    final byDate = {for (final o in copy.occurrences) o.occurrenceDate: o};
    expect(byDate.keys.toList()..sort(), ['2026-11-10', '2026-11-11', '2026-11-12', '2026-11-13']);
    expect(byDate['2026-11-10']!.status, OccurrenceStatus.OCCURRENCE_STATUS_SKIPPED);
    expect(byDate['2026-11-11']!.status, OccurrenceStatus.OCCURRENCE_STATUS_OVERDUE);
    expect(byDate['2026-11-12']!.status, OccurrenceStatus.OCCURRENCE_STATUS_COMPLETED);
    expect(byDate['2026-11-13']!.status, OccurrenceStatus.OCCURRENCE_STATUS_SKIPPED);
    for (final row in copy.occurrences) {
      expect(row.planId, plan);
      expect(row.id, occurrence(plan, row.occurrenceDate));
      expect(row.title, 'Coffee');
      expect(row.amountMinor, Int64(-900));
      expect(row.accountId, books.account);
    }
    // The two reads, by the row they belong to, at the clock they were read.
    expect(
      {for (final r in copy.occurrenceReads) r.occurrenceId: r.reminderReadAtMs},
      {
        occurrence(plan, '2026-11-11'): Int64(asOf.millisecondsSinceEpoch),
        occurrence(plan, '2026-11-13'): Int64(asOf.millisecondsSinceEpoch),
      },
    );
    // The confirming record names the row that is in the copy, so the copy can be read back.
    expect(
      copy.records.singleWhere((r) => r.hasPlanOccurrenceId()).planOccurrenceId,
      occurrence(plan, '2026-11-12'),
    );
  });

  test('a copy with no decided date lists no occurrence and no read mark', () async {
    final books = await openBooks(devices.phone.ledger);
    await dailyPlan(books);
    final copy = await copyOfPhone();
    expect(copy.plans, hasLength(1));
    expect(copy.occurrences, isEmpty);
    expect(copy.occurrenceReads, isEmpty);
  });

  test('saved to a file and moved into an empty device, every state is as it was', () async {
    final books = await openBooks(devices.phone.ledger);
    final plan = await dailyPlan(books);
    final plans = devices.phone.plans;
    ok(await plans.skip(occurrence(plan, '2026-11-10'), asOf: asOf));
    ok(await plans.markRead(occurrence(plan, '2026-11-11'), asOf: asOf));
    ok(
      await plans.confirm(
        occurrence(plan, '2026-11-12'),
        ConfirmOccurrenceRequest(),
        asOf: asOf,
      ),
    );
    ok(await plans.markRead(occurrence(plan, '2026-11-13'), asOf: asOf));
    ok(await plans.skip(occurrence(plan, '2026-11-13'), asOf: asOf));

    // What the person saves, and what the move reads: the file's bytes, nothing in between.
    final file = utf8.encode(jsonEncode((await copyOfPhone()).toProto3Json()));
    final result = await MoveIn(devices.laptop.prudent).run(MoveIn.read(file));
    final summary = switch (result) {
      MovedIn(:final summary) => summary,
      MoveInRefused(:final refusal) => fail('expected the move to be written, got $refusal'),
    };
    expect(summary.skippedOccurrences, 2);
    expect(summary.readReminders, 2);

    // The stored states are the same records, the confirmation is the same record, and the
    // laptop reads the same answers as the phone.
    List<OccurrenceState> states(PrudentLocalStore store) =>
        ok(store.occurrences.list())..sort((a, b) => a.id.compareTo(b.id));
    expect(states(devices.laptop.prudent), states(devices.phone.prudent));
    expect(states(devices.laptop.prudent), hasLength(3));
    final confirmation = DerivedIds.confirmation(occurrence(plan, '2026-11-12'));
    expect(
      ok(devices.laptop.prudent.records.get(confirmation)),
      ok(devices.phone.prudent.records.get(confirmation)),
    );
    Future<List<String>> overdue(PlanLedger on) async => [
      for (final o in ok(await on.overdue(asOf: asOf)).value.occurrences) o.occurrenceDate,
    ];
    Future<List<String>> reminders(PlanLedger on) async => [
      for (final r in ok(await on.reminders(asOf: asOf)).value.reminders)
        '${r.occurrence.occurrenceDate} ${r.read}',
    ];
    expect(await overdue(devices.laptop.plans), await overdue(devices.phone.plans));
    // The 11th is overdue and read, and the 10th, 12th and 13th, decided, have no reminder.
    expect(await reminders(devices.laptop.plans), await reminders(devices.phone.plans));
    expect(
      (await reminders(devices.laptop.plans)).where((r) => r.startsWith('2026-11-11')),
      ['2026-11-11 true'],
    );
    expect(ok(IntegrityRunner(devices.laptop.prudent).evaluate()), isEmpty);
  });
}
