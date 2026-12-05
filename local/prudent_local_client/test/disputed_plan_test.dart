// ADR-163: the occurrence and reminder lists a device reads from the plan ledger say, beside the
// list, which plans they leave out because two devices disagree about them — in the planned cash flow
// of the overview, in the reminder centre and on the plan's own page, in all three languages. A bare
// list would read as "nothing is planned" when it means "nothing is planned that the devices agree
// on" (the review of jlogicsoftware/prudent#269, nit 3; jlogicsoftware/prudent#274).
//
// Two real devices sync a plan, each changes its amount apart, and the phone is driven through its
// real screens. Dates follow the real clock, because the app reads it.
import 'package:fixnum/fixnum.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prudent_proto/generated/prudent/v1/plans.pb.dart' as wire;
import 'package:prudent_ui/l10n/generated/prudent_localizations.dart';
import 'package:prudent_ui/reminder/reminders_screen.dart';
import 'package:zen_ui_widgets/zen_ui_widgets.dart';

import 'support/ledger_setup.dart';
import 'support/local_app_harness.dart';
import 'support/two_local_devices.dart';

void main() {
  /// A plan with a reminder, due in three days (the app's own clock decides "today", in UTC here), that
  /// the laptop and the phone then each give another amount while apart: the plan is disputed.
  Future<TwoLocalDevices> disputed(WidgetTester tester) async {
    final devices = await twoDevices(tester);
    await tester.runAsync(() async {
      final books = await openBooks(devices.laptop.ledger);
      final due = DateTime.now().toUtc().add(const Duration(days: 3));
      final date =
          '${due.year}-${due.month.toString().padLeft(2, '0')}-${due.day.toString().padLeft(2, '0')}';
      wire.CreatePlanRequest request(int amount) => wire.CreatePlanRequest(
        title: 'Rent',
        amountMinor: Int64(amount),
        currency: 'PLN',
        accountId: books.account,
        categoryId: books.category,
        recurrence: wire.Recurrence(
          frequency: wire.RecurrenceFrequency.RECURRENCE_FREQUENCY_ONCE,
          startDate: date,
          timeZone: 'UTC',
        ),
        reminder: wire.Reminder(enabled: true, leadDays: 7),
      );
      wire.UpdatePlanRequest update(int amount) {
        final r = request(amount);
        return wire.UpdatePlanRequest(
          title: r.title,
          amountMinor: r.amountMinor,
          currency: r.currency,
          accountId: r.accountId,
          categoryId: r.categoryId,
          recurrence: r.recurrence,
          reminder: r.reminder,
        );
      }

      final plan = ok(await devices.laptop.plans.createPlan(request(-1000)));
      await devices.sync();
      ok(await devices.laptop.plans.replacePlan(plan.id, update(-1200)));
      ok(await devices.phone.plans.replacePlan(plan.id, update(-1500)));
      await devices.sync();
    });
    return devices;
  }

  for (final language in ['en', 'uk', 'pl']) {
    testWidgets(
      'a disputed plan is left out and said beside planned cash flow and the reminder centre ($language)',
      (tester) async {
        final devices = await disputed(tester);
        final app = await LocalAppHarness.pump(
          tester,
          devices.phone,
          locale: Locale(language),
        );
        final t = lookupPrudentLocalizations(Locale(language));
        final words = t.unsettledPlansNote(1);

        // The overview's planned section: nothing is counted from the disputed plan, and it says so.
        expect(find.text(t.plannedCashFlowTitle), findsOneWidget);
        expect(find.text(words), findsOneWidget);
        expect(find.text(t.plannedCashFlowEmpty(30)), findsOneWidget);

        // The reminder centre says it too, above an empty list.
        // Nothing is unread: the disputed plan's reminder is left out too.
        await app.tapFinder(
          find.byWidgetPredicate(
            (w) => w is ZenIconButton && w.label == t.remindersOpen(0),
          ),
        );
        expect(find.byType(RemindersScreen), findsOneWidget);
        expect(find.text(words), findsNWidgets(2));
        expect(find.text(t.remindersEmpty), findsOneWidget);
        await app.settle();
      },
    );
  }

  testWidgets(
    "the disputed plan's own page says why it lists no occurrence, and the words go once it is settled",
    (tester) async {
      final devices = await disputed(tester);
      final app = await LocalAppHarness.pump(tester, devices.phone);
      final t = lookupPrudentLocalizations(const Locale('en'));
      final overview = t.unsettledPlansNote(1);

      await app.openTab(t.navSettings);
      await app.tapText(t.plansTitle);
      await app.tapText('Rent');
      expect(find.text(t.unsettledPlanNote), findsOneWidget);
      expect(find.text(t.planOccurrencesEmpty), findsOneWidget);

      // Settle it through the store, as the conflict screen's "Keep this version" does.
      await app.run(() async {
        final plans = devices.phone.prudent.plans;
        final conflict = plans.conflicts().dataOrNull!.single;
        final laptopSide = conflict.sides.firstWhere(
          (side) => side.deviceName == 'Laptop',
        );
        await plans.resolve(conflict.id, laptopSide.value);
      });
      expect(find.text(t.unsettledPlanNote), findsNothing);
      expect(find.text(t.planOccurrencesEmpty), findsNothing);
      expect(find.text(overview), findsNothing);
    },
  );

  testWidgets('a settled plan shows no words at all', (tester) async {
    final devices = await twoDevices(tester);
    await tester.runAsync(() async {
      await openBooks(devices.phone.ledger);
    });
    await LocalAppHarness.pump(tester, devices.phone);
    expect(find.textContaining('disagree about'), findsNothing);
  });
}
