// jlogicsoftware/prudent#322: Prudent Local's refusals of "delete the account with its
// transactions" reach the screen as a sentence in the person's language that says what to do. The
// store's own text, which is English and names a record by its internal id, never does.
//
// The refusals are the real ones: two devices sync a disputed record, or the ledger holds a plan,
// and the app is driven through its screens to the delete form.
import 'package:fixnum/fixnum.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prudent_local_client/l10n/generated/local_localizations.dart';
import 'package:prudent_local_store/prudent_local_store.dart' show PlanLedger;
import 'package:prudent_proto/generated/prudent/v1/plans.pb.dart' as wire;
import 'package:prudent_ui/account/delete_account_form.dart';
import 'package:prudent_ui/l10n/generated/prudent_localizations.dart';
import 'package:zen_ui_widgets/zen_ui_widgets.dart';

import 'support/ledger_setup.dart';
import 'support/local_app_harness.dart';

Finder _button(String label) => find.byWidgetPredicate(
  (widget) => widget is ZenButton && widget.label == label,
);

void main() {
  /// Settings, Accounts, the account's delete action, both confirmations.
  Future<void> deleteWallet(
    WidgetTester tester,
    LocalAppHarness app,
    PrudentLocalizations t,
  ) async {
    await app.openTab(t.navSettings);
    await app.tapText(t.accountsTitle);
    tester
        .widget<ZenListItemActions>(find.byType(ZenListItemActions))
        .actions
        .last
        .onPressed!();
    await app.settle();
    await app.tapFinder(_button(t.accountDeleteContinue));
    final phrase = t.accountDeletePhrase;
    await tester.enterText(
      find.byWidgetPredicate(
        (widget) =>
            widget is ZenTextField &&
            widget.label == t.accountDeletePhraseField(phrase),
      ),
      phrase,
    );
    await tester.pump();
    await app.tapReal(_button(t.accountDeleteAction));
  }

  for (final language in ['en', 'uk', 'pl']) {
    final t = lookupPrudentLocalizations(Locale(language));

    testWidgets(
      'a record in conflict is said with where to settle it ($language)',
      (tester) async {
        final devices = await twoDevices(tester);
        late String record;
        await tester.runAsync(() async {
          final books = await openBooks(devices.laptop.ledger);
          record = (await addRecord(devices.laptop.ledger, books)).id;
          await devices.sync();
          await editAmount(devices.laptop.ledger, books, record, -1200);
          await editAmount(devices.phone.ledger, books, record, -1500);
          await devices.sync();
        });
        final app = await LocalAppHarness.pump(
          tester,
          devices.phone,
          locale: Locale(language),
        );
        await deleteWallet(tester, app, t);

        expect(find.byType(DeleteAccountForm), findsOneWidget);
        expect(find.text(t.accountDeleteInConflict), findsOneWidget);
        expect(find.textContaining(record), findsNothing);
        expect(find.textContaining('before writing it'), findsNothing);
        expect(devices.phone.prudent.accounts.list().dataOrNull, hasLength(1));
        // The sentence names the page as the app itself names it.
        expect(
          t.accountDeleteInConflict,
          contains(
            lookupLocalLocalizations(Locale(language)).settingsConflicts,
          ),
        );
        expect(t.accountDeleteInConflict, contains(t.settingsTitle));
      },
    );

    testWidgets('a plan on the account is said with what to do ($language)', (
      tester,
    ) async {
      final devices = await twoDevices(tester);
      await tester.runAsync(() async {
        final books = await openBooks(devices.phone.ledger);
        ok(
          await PlanLedger(devices.phone.prudent).createPlan(
            wire.CreatePlanRequest(
              title: 'Rent',
              amountMinor: Int64(-2000),
              currency: 'PLN',
              accountId: books.account,
              categoryId: books.category,
              recurrence: wire.Recurrence(
                frequency:
                    wire.RecurrenceFrequency.RECURRENCE_FREQUENCY_MONTHLY,
                interval: 1,
                startDate: '2026-11-20',
                timeZone: 'Europe/Warsaw',
              ),
            ),
          ),
        );
      });
      final app = await LocalAppHarness.pump(
        tester,
        devices.phone,
        locale: Locale(language),
      );
      await deleteWallet(tester, app, t);

      expect(find.byType(DeleteAccountForm), findsOneWidget);
      expect(find.text(t.accountDeleteHasPlans), findsOneWidget);
      expect(
        find.textContaining('This account still has plans. '),
        findsNothing,
      );
      expect(devices.phone.prudent.accounts.list().dataOrNull, hasLength(1));
    });
  }
}
