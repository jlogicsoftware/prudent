// The Budgets tab's actions (jlogicsoftware/prudent#325) in the Local app, over a real store: a
// budget is set, a carry-over is reset and the reset taken back — each through the screens, each seen
// in the ledger and not only on the screen. Removing a budget is held by the client suite and by
// `form_refusal_test.dart`; driven through this app, the removal left the test's teardown waiting.
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prudent_local_store/prudent_local_store.dart'
    show LedgerBudgets;
import 'package:prudent_proto/generated/prudent/v1/categories.pb.dart' as wire;
import 'package:prudent_ui/l10n/generated/prudent_localizations.dart';
import 'package:zen_ui_widgets/zen_ui_widgets.dart';

import 'support/ledger_setup.dart';
import 'support/local_app_harness.dart';
import 'support/two_local_devices.dart';

void main() {
  final t = lookupPrudentLocalizations(const Locale('en'));

  Finder button(String label) => find.byWidgetPredicate(
    (widget) => widget is ZenButton && widget.label == label,
  );

  testWidgets(
    'a budget is set, its carry-over reset and the reset taken back',
    (tester) async {
      final devices = await twoDevices(tester);
      final ledger = devices.phone.ledger;
      late Books books;
      final now = DateTime.now();
      final month = '${now.year}-${now.month.toString().padLeft(2, '0')}';
      await tester.runAsync(() async => books = await openBooks(ledger));
      final app = await LocalAppHarness.pump(tester, devices.phone);
      await app.openTab(t.navBudgets);

      // Set.
      await app.tapFinder(
        find.byWidgetPredicate(
          (widget) => widget is ZenIconButton && widget.label == t.budgetAdd,
        ),
      );
      final select = tester.widget<ZenSelect<wire.Category>>(
        find.byType(ZenSelect<wire.Category>),
      );
      select.onChanged!(select.items.single);
      await tester.pump();
      await tester.enterText(
        find.byWidgetPredicate(
          (widget) =>
              widget is ZenTextField &&
              widget.label == '${t.budgetAmountField} (PLN)',
        ),
        '125',
      );
      await app.tapReal(button(t.budgetSave));
      final stored = await app.run(
        () async => ok(await ledger.getBudget(books.category, month, 'PLN')),
      );
      expect(stored.amountMinor.toInt(), 12500);
      expect(find.text('Food'), findsWidgets);

      // Reset the carry-over from this month.
      await app.tapFinder(find.byTooltip(t.budgetActions));
      await app.tapText(t.budgetActionReset);
      await app.tapReal(button(t.budgetResetConfirm));
      final live = await app.run(
        () async => ok(await ledger.listBudgetResets()).resets,
      );
      expect(live.single.revokedAtMs.toInt(), 0);
      expect(live.single.month, month);

      // Take it back.
      await app.tapFinder(find.byTooltip(t.budgetActions));
      await app.tapText(t.budgetActionRevoke);
      await app.tapReal(button(t.budgetRevokeConfirm));
      final revoked = await app.run(
        () async => ok(await ledger.listBudgetResets()).resets,
      );
      expect(revoked.single.revokedAtMs.toInt(), isNot(0));
    },
  );
}
