// The data copy carries what Local stores about an occurrence — a skipped date, a reminder-read mark
// and the confirmation of a date — and Move my data in reads it back (ADR-164, jlogicsoftware/prudent#288).
// Two real devices: the phone makes the ledger, the laptop is the empty store the copy moves into.
import 'dart:convert';

import 'package:fixnum/fixnum.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prudent_local_client/core/local_session.dart';
import 'package:prudent_local_client/repository/local_data_export.dart';
import 'package:prudent_local_store/prudent_local_store.dart'
    show
        DerivedIds,
        ImportKey,
        IntegrityRunner,
        MoveIn,
        MoveInRefused,
        MoveInResult,
        MovedIn,
        OccurrenceState,
        PlanLedger,
        Posting,
        PrudentLocalStore,
        Record;
import 'package:prudent_proto/generated/prudent/v1/accounts.pb.dart'
    show AccountType, CreateAccountRequest, CurrencyBalance;
import 'package:prudent_proto/generated/prudent/v1/plans.pb.dart';
import 'package:prudent_proto/generated/prudent/v1/privacy.pb.dart';
import 'package:prudent_proto/generated/prudent/v1/records.pb.dart'
    show UpdateRecordRequest;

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
  Future<String> dailyPlan(Books books, {LocalSession? on}) async {
    final plan = ok(
      await (on ?? devices.phone).plans.createPlan(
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

  test('an imported payment moved, imported again and restored can be moved too (ADR-198)', () async {
    final books = await openBooks(devices.phone.ledger);
    Future<String> account(LocalSession on, String name) async => ok(
      await on.ledger.createAccount(
        CreateAccountRequest(
          name: name,
          type: AccountType.ACCOUNT_TYPE_CASH,
          isActive: true,
          balances: [CurrencyBalance(currency: 'PLN')],
        ),
      ),
    ).value.id;
    final other = await account(devices.phone, 'Other');
    Future<String> move(LocalSession on, String id) async => ok(
      await on.ledger.updateRecord(
        id,
        UpdateRecordRequest(
          title: 'Bread',
          amountMinor: Int64(-710),
          currency: 'PLN',
          date: '2026-11-10',
          accountId: other,
          categoryId: books.category,
        ),
      ),
    ).id;

    final key = ImportKey(fingerprint: 'v1:${'a' * 64}', occurrence: 1);
    final row = Record(
      id: DerivedIds.imported(books.account, key.fingerprint, 1),
      title: 'Bread',
      posting: Posting(
        accountId: books.account,
        currency: 'PLN',
        amountMinor: Int64(-710),
      ),
      date: '2026-11-10',
      categoryId: books.category,
      importKey: key,
    );
    ok(await devices.phone.prudent.putRecord(row.deepCopy()));
    final first = await move(devices.phone, row.id);
    ok(await devices.phone.prudent.putRecord(row.deepCopy()..rekeyedBefore = Int64(1)));

    final file = utf8.encode(jsonEncode((await copyOfPhone()).toProto3Json()));
    final result = await MoveIn(devices.laptop.prudent).run(MoveIn.read(file));
    expect(result, isA<MovedIn>());
    final records = devices.laptop.prudent.records;
    expect(ok(records.get(first)).rekeyedFrom, row.id);
    expect(ok(records.get(row.id)).rekeyedBefore, Int64(1));

    // Also when the first is deleted before the second is moved: two payments, two ids.
    ok(await devices.laptop.ledger.deleteRecord(first));
    expect(await move(devices.laptop, row.id), DerivedIds.rekeyed(row.id, 2));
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

  /// What the person saves and what the move reads: the file's bytes, nothing in between.
  Future<List<int>> fileOf(LocalSession device) async => utf8.encode(
    jsonEncode(
      ok(
        await LocalDataExport(now: () => asOf)
            .build(device.ledger, device.plans),
      ).toProto3Json(),
    ),
  );

  /// Moves [file] into a store that has nothing in it, and returns the move's answer and that store.
  Future<(MoveInResult, TwoLocalDevices)> moveIntoEmpty(List<int> file) async {
    final empty = await TwoLocalDevices.create();
    addTearDown(empty.dispose);
    return (await MoveIn(empty.laptop.prudent).run(MoveIn.read(file)), empty);
  }

  /// A COMPLETED row of the copy is a date a record confirmed, so the record travels with it: the
  /// file would otherwise be refused by move-in (`occurrence.unpaired`, jlogicsoftware/prudent#358).
  void expectCompletedRowsHaveTheirRecords(DataExport copy) {
    for (final row in copy.occurrences) {
      final confirming = copy.records.where(
        (r) => r.planOccurrenceId == row.id,
      );
      expect(
        row.status == OccurrenceStatus.OCCURRENCE_STATUS_COMPLETED,
        confirming.isNotEmpty,
        reason:
            '${row.occurrenceDate}: a COMPLETED row and its confirming record go in together',
      );
    }
  }

  group(
    'a confirmation two devices disagree about (jlogicsoftware/prudent#358)',
    () {
      late Books books;
      late String plan;
      late String day;
      late String confirmation;

      /// The laptop confirms the 12th and syncs; apart, [editor] edits the confirming record's amount
      /// while [deleter] deletes it, the delete written first or last; they sync again.
      Future<void> disputeConfirmation({
        required LocalSession deleter,
        required LocalSession editor,
        required bool deleteFirst,
      }) async {
        books = await openBooks(devices.laptop.ledger);
        plan = await dailyPlan(books, on: devices.laptop);
        day = occurrence(plan, '2026-11-12');
        confirmation = DerivedIds.confirmation(day);
        ok(
          await devices.laptop.plans.confirm(
            day,
            ConfirmOccurrenceRequest(),
            asOf: asOf,
          ),
        );
        await devices.sync();
        final made = ok(editor.prudent.records.get(confirmation));
        Future<void> delete() async =>
            ok(await deleter.ledger.deleteRecord(confirmation));
        Future<void> edit() async => ok(
          await editor.ledger.updateRecord(
            confirmation,
            UpdateRecordRequest(
              title: made.title,
              amountMinor: Int64(-950),
              date: made.date,
              categoryId: books.category,
              accountId: books.account,
              currency: 'PLN',
            ),
          ),
        );
        if (deleteFirst) {
          await delete();
          await edit();
        } else {
          await edit();
          await delete();
        }
        await devices.sync();
      }

      /// The coupling this scenario rests on: `PlanLedger` calls a date completed when its
      /// confirming record exists *or has any conflict*, while the copy lists only the records the
      /// store shows. They agree only because jZen shows a record in conflict, so every id the store
      /// holds in conflict must be in its list; a jZen that hid one would fail here first.
      void expectEveryConflictedRecordIsShown(LocalSession device) {
        final shown = ok(device.prudent.records.list()).map((r) => r.id).toSet();
        for (final conflict in ok(device.prudent.records.conflicts())) {
          expect(
            shown,
            contains(conflict.id),
            reason: '${device.deviceName}: a record in conflict is not shown',
          );
        }
      }

      for (final (laptopDeletes, deleteFirst) in [
        (true, true),
        (false, true),
        (true, false),
        (false, false),
      ]) {
        test(
          'a delete against an edit: the record stays in the copy beside its COMPLETED row, and the copy '
          'moves in (the ${laptopDeletes ? 'laptop' : 'phone'} deleted, '
          'the delete written ${deleteFirst ? 'first' : 'last'})',
          () async {
            final deleter = laptopDeletes ? devices.laptop : devices.phone;
            final editor = laptopDeletes ? devices.phone : devices.laptop;
            await disputeConfirmation(
              deleter: deleter,
              editor: editor,
              deleteFirst: deleteFirst,
            );

            for (final device in [devices.laptop, devices.phone]) {
              // How the store holds it: a delete conflict, and the record is still the store's shown one.
              final conflict = ok(device.prudent.records.conflicts()).single;
              expectEveryConflictedRecordIsShown(device);
              expect(conflict.id, confirmation);
              expect(conflict.isDeleteConflict, isTrue);
              expect(
                ok(device.prudent.records.list()).map((r) => r.id),
                contains(confirmation),
              );

              final copy = ok(
                await LocalDataExport(now: () => asOf)
                    .build(device.ledger, device.plans),
              );
              final row = copy.occurrences.singleWhere(
                (o) => o.occurrenceDate == '2026-11-12',
              );
              expect(row.status, OccurrenceStatus.OCCURRENCE_STATUS_COMPLETED);
              expectCompletedRowsHaveTheirRecords(copy);
              // "As this device shows it": the edited amount, not a version that is gone.
              expect(
                copy.records
                    .singleWhere((r) => r.planOccurrenceId == day)
                    .amountMinor,
                Int64(-950),
              );

              final (result, empty) = await moveIntoEmpty(await fileOf(device));
              expect(
                result,
                isA<MovedIn>(),
                reason: '${device.deviceName}: $result',
              );
              expect(
                ok(empty.laptop.prudent.records.get(confirmation))
                    .planLink
                    .occurrenceDate,
                '2026-11-12',
              );
              expect(
                ok(
                  await empty.laptop.plans.occurrenceOf(
                    plan,
                    '2026-11-12',
                    asOf: asOf,
                  ),
                ).status,
                OccurrenceStatus.OCCURRENCE_STATUS_COMPLETED,
              );
            }
          },
        );
      }

      test('once the person keeps it deleted, the date is no longer completed and nothing is unpaired', () async {
        await disputeConfirmation(
          deleter: devices.laptop,
          editor: devices.phone,
          deleteFirst: true,
        );
        final records = devices.phone.prudent.records;
        final conflict = ok(records.conflicts()).single;
        final deleted = conflict.sides.firstWhere((side) => side.value == null);
        ok(await records.resolve(conflict.id, deleted.value));
        await devices.sync();

        for (final device in [devices.laptop, devices.phone]) {
          final copy = ok(
            await LocalDataExport(now: () => asOf)
                .build(device.ledger, device.plans),
          );
          expect(copy.records.where((r) => r.hasPlanOccurrenceId()), isEmpty);
          // Nobody stores anything about the date any more, so it is not listed at all.
          expect(copy.occurrences, isEmpty);
          expectCompletedRowsHaveTheirRecords(copy);
          final (result, _) = await moveIntoEmpty(await fileOf(device));
          expect(
            result,
            isA<MovedIn>(),
            reason: '${device.deviceName}: $result',
          );
        }
      });
    },
  );

  test('a skip that met a confirmation is exported as completed, the skip is not in the copy, and it moves in', () async {
    final books = await openBooks(devices.laptop.ledger);
    final plan = await dailyPlan(books, on: devices.laptop);
    final day = occurrence(plan, '2026-11-12');
    await devices.sync();
    // Apart: one device skips the date, the other pays it.
    ok(await devices.laptop.plans.skip(day, asOf: asOf));
    ok(
      await devices.phone.plans.confirm(
        day,
        ConfirmOccurrenceRequest(),
        asOf: asOf,
      ),
    );
    await devices.sync();

    for (final device in [devices.laptop, devices.phone]) {
      // The store still holds both, and says so (ADR-119).
      expect(
        ok(device.prudent.occurrences.list()).where((s) => s.skipped),
        hasLength(1),
      );
      expect(
        ok(IntegrityRunner(device.prudent).evaluate())
            .map((issue) => issue.code),
        ['occurrence.skipped_and_paid'],
      );

      final copy = ok(
        await LocalDataExport(now: () => asOf)
            .build(device.ledger, device.plans),
      );
      // One row for the date, with the one status the server's document has: completed wins.
      final row = copy.occurrences.singleWhere(
        (o) => o.occurrenceDate == '2026-11-12',
      );
      expect(row.status, OccurrenceStatus.OCCURRENCE_STATUS_COMPLETED);
      expectCompletedRowsHaveTheirRecords(copy);

      final (result, empty) = await moveIntoEmpty(await fileOf(device));
      final summary = switch (result) {
        MovedIn(:final summary) => summary,
        MoveInRefused(:final refusal) => fail(
          'expected the move to be written, got $refusal',
        ),
      };
      // The skip is lost, the confirmation is not, and nothing is left to disagree about.
      expect(summary.skippedOccurrences, 0);
      expect(
        ok(empty.laptop.prudent.occurrences.list()).where((s) => s.skipped),
        isEmpty,
      );
      expect(
        ok(empty.laptop.prudent.records.get(DerivedIds.confirmation(day)))
            .planLink
            .occurrenceDate,
        '2026-11-12',
      );
      expect(ok(IntegrityRunner(empty.laptop.prudent).evaluate()), isEmpty);
    }
  });

  test('a plan one device deleted while the other confirmed a date: the record is copied detached and the copy moves in', () async {
    final books = await openBooks(devices.laptop.ledger);
    final plan = await dailyPlan(books, on: devices.laptop);
    final day = occurrence(plan, '2026-11-12');
    await devices.sync();
    // Apart: the laptop deletes the plan, the phone pays one of its dates.
    ok(await devices.laptop.plans.deletePlan(plan));
    ok(await devices.phone.plans.confirm(day, ConfirmOccurrenceRequest(), asOf: asOf));
    await devices.sync();

    for (final device in [devices.laptop, devices.phone]) {
      final copy = ok(await LocalDataExport(now: () => asOf).build(device.ledger, device.plans));
      // The plan is gone, so no row lists the date; the record stays as a plain one and no longer
      // names a plan or an occurrence (`Ledger._recordWire`: a record of a deleted plan reads as
      // detached), so move-in finds nothing to pair.
      expect(copy.plans, isEmpty);
      expect(copy.occurrences, isEmpty);
      final record = copy.records.single;
      expect(record.title, 'Coffee');
      expect(record.hasPlanId(), isFalse);
      expect(record.hasPlanOccurrenceId(), isFalse);
      expectCompletedRowsHaveTheirRecords(copy);

      final (result, empty) = await moveIntoEmpty(await fileOf(device));
      expect(result, isA<MovedIn>(), reason: '${device.deviceName}: $result');
      expect(ok(empty.laptop.prudent.records.list()), hasLength(1));
      expect(ok(IntegrityRunner(empty.laptop.prudent).evaluate()), isEmpty);
    }
  });
}
