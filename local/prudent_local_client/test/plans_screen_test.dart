// The plans screens in Prudent Local (jlogicsoftware/prudent#326): reached from Settings, over the
// real ledger on a real store, so a plan made here is the plan the store holds, and one a device
// holds is the one the list shows. The screens themselves are the shared ones, held in detail by
// `client/test/plan_views_test.dart` over the server; this proves the same flow on the device's own
// repository. Deleting is held over the ledger in `form_refusal_test.dart` and over the shared screen
// in the client suite: driven through this harness, a delete left the test's teardown waiting on the
// store (not diagnosed; the same delete over the ledger alone finishes).
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prudent_local_core/prudent_local_core.dart' show PlanZones;
import 'package:prudent_local_store/prudent_local_store.dart';
import 'package:prudent_proto/generated/prudent/v1/plans.pb.dart' as wire;
import 'package:prudent_ui/l10n/generated/prudent_localizations.dart';
import 'package:prudent_ui/plan/plan_form.dart';
import 'package:prudent_ui/plan/plan_time_zones.dart';
import 'package:zen_ui_widgets/zen_ui_widgets.dart';

import 'support/ledger_setup.dart';
import 'support/local_app_harness.dart';

Finder _field(String label) => find.byWidgetPredicate(
  (widget) => widget is ZenTextField && widget.label == label,
);

/// Presses a button by calling its handler on the real event loop, which is what a press does. The
/// form is taller than a test window, and a tap at the bottom of its scroll view misses the button
/// the scroll view clips, so the handler is called rather than the pixel tapped.
Future<void> press(
  LocalAppHarness app,
  WidgetTester tester,
  String label,
) async {
  final button = tester.widget<ZenButton>(
    find.byWidgetPredicate((w) => w is ZenButton && w.label == label).last,
  );
  await tester.runAsync(() async {
    button.onPressed!();
    await Future<void>.delayed(const Duration(seconds: 2));
  });
  await app.settle();
}

void main() {
  final t = lookupPrudentLocalizations(const Locale('en'));

  Future<LocalAppHarness> open(WidgetTester tester) async {
    final devices = await twoDevices(tester);
    await tester.runAsync(() async {
      await openBooks(devices.phone.ledger);
    });
    final app = await LocalAppHarness.pump(
      tester,
      devices.phone,
      overrides: [
        deviceTimeZoneProvider.overrideWith((ref) async => 'Europe/Warsaw'),
      ],
    );
    await app.openTab(t.navSettings);
    await app.tapText(t.plansTitle);
    return app;
  }

  testWidgets('a plan is made, listed and edited on the device', (
    tester,
  ) async {
    final app = await open(tester);
    final plans = PlanLedger(app.session.prudent);
    Future<List<wire.Plan>> stored() async =>
        ok((await tester.runAsync(plans.listPlans))!).plans;

    expect(find.text(t.plansEmpty), findsOneWidget);
    await app.tapFinder(
      find.byWidgetPredicate((w) => w is ZenIconButton && w.label == t.planNew),
    );
    await tester.enterText(_field(t.recordsTitleField), 'Internet');
    await tester.enterText(_field('${t.recordsAmountField} (PLN)'), '59.90');
    tester
        .widget<ZenSwitchRow>(
          find.descendant(
            of: find.byType(PlanForm),
            matching: find.byType(ZenSwitchRow),
          ),
        )
        .onChanged!(true);
    await tester.pump();
    tester.widget<ZenSelect<int>>(find.byType(ZenSelect<int>)).onChanged!(3);
    await tester.pump();
    // The press reaches the store, so its handler has to start on the real event loop.
    await press(app, tester, t.planSave);

    final created = (await stored()).single;
    expect(created.title, 'Internet');
    expect(created.amountMinor.toInt(), -5990);
    expect(created.recurrence.timeZone, 'Europe/Warsaw');
    expect(created.reminder.enabled, isTrue);
    expect(created.reminder.leadDays, 3);
    expect(find.text('Internet'), findsOneWidget);
    expect(find.textContaining('Reminder: 3 days before'), findsOneWidget);

    await app.tapText('Internet');
    await app.tapFinder(
      find.byWidgetPredicate(
        (w) => w is ZenIconButton && w.label == t.planEdit,
      ),
    );
    await tester.enterText(_field(t.recordsTitleField), 'Fibre');
    await press(app, tester, t.planSave);
    expect((await stored()).single.title, 'Fibre');
    expect((await stored()).single.reminder.leadDays, 3);
  });

  test('every zone the form offers is one Prudent Local accepts', () {
    for (final zone in planTimeZoneChoices) {
      expect(PlanZones.isValid(zone), isTrue, reason: zone);
    }
  });
}
