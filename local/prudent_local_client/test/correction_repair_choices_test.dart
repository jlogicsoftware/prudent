// The repair prompts that ask "which one?" name what tells the choices apart (jlogicsoftware/prudent
// #320): two balance corrections made in the app on one date share a title and a date, and two
// carry-over resets of one slot share a month and a currency, so the choices say the balance and the
// change, or the discarded carry-over, the time and whether this device made it.
import 'package:fixnum/fixnum.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prudent_local_client/l10n/generated/local_localizations.dart';
import 'package:prudent_local_client/l10n/pl_store_localizations.dart';
import 'package:prudent_local_store/prudent_local_store.dart';
import 'package:prudent_proto/generated/prudent/v1/records.pb.dart' as wire;
import 'package:prudent_ui/l10n/generated/prudent_localizations.dart';
import 'package:zen_ui_store/zen_ui_store.dart';
import 'package:zen_ui_widgets/zen_ui_widgets.dart';

import 'support/ledger_setup.dart';
import 'support/local_app_harness.dart';

/// The text of every radio option of the open choice prompt.
List<String> _optionTexts(WidgetTester tester) => [
  for (final text in tester.widgetList<Text>(
    find.descendant(
      of: find.byType(ZenRadioGroup<String>),
      matching: find.byType(Text),
    ),
  ))
    text.data ?? '',
];

void main() {
  for (final tag in ['en', 'uk', 'pl']) {
    final locale = Locale(tag);

    testWidgets(
      'two corrections of one date are two different choices in $tag',
      (tester) async {
        final t = lookupPrudentLocalizations(locale);
        final l = lookupLocalLocalizations(locale);
        final s = tag == 'pl'
            ? PlStoreLocalizations()
            : lookupStoreLocalizations(locale);
        final devices = await twoDevices(tester);
        await tester.runAsync(() async {
          final books = await openBooks(devices.laptop.ledger);
          await devices.sync();
          // Apart, on the same date, each asks for another balance of the same 100.00 account.
          for (final (ledger, target) in [
            (devices.laptop.ledger, 7000),
            (devices.phone.ledger, 5000),
          ]) {
            ok(
              await ledger.createCorrection(
                wire.CreateCorrectionRequest(
                  accountId: books.account,
                  currency: 'PLN',
                  balanceMinor: Int64(target),
                  date: '2026-11-05',
                ),
              ),
            );
          }
          await devices.sync();
        });
        final app = await LocalAppHarness.pump(
          tester,
          devices.phone,
          locale: locale,
        );
        await app.openTab(t.navSettings);
        await app.tapText(l.settingsConflicts);
        await app.tapText(l.issueCorrectionsMadeApart);

        for (final action in [
          l.actionDeleteOneCorrection,
          l.actionKeepOneCorrection,
        ]) {
          await app.tapReal(
            find.text(action),
            wait: const Duration(milliseconds: 100),
          );
          final options = _optionTexts(tester);
          expect(options, hasLength(2), reason: action);
          expect(options.toSet(), hasLength(2), reason: '$action: $options');
          expect(
            options,
            unorderedEquals([
              l.choiceCorrection(
                'Balance correction',
                '2026-11-05',
                '70.00 PLN',
                '-30.00',
              ),
              l.choiceCorrection(
                'Balance correction',
                '2026-11-05',
                '50.00 PLN',
                '-50.00',
              ),
            ]),
          );
          // Cancelling writes nothing and leaves the issue.
          await app.tapReal(find.text(s.cancelButton));
        }
      },
    );

    testWidgets(
      'two resets of one slot say what each discarded and which device made it in $tag',
      (tester) async {
        final t = lookupPrudentLocalizations(locale);
        final l = lookupLocalLocalizations(locale);
        final devices = await twoDevices(tester);
        await tester.runAsync(() async {
          final books = await openBooks(devices.laptop.ledger);
          await devices.sync();
          // Apart, each device takes back the carry-over of one slot, discarding another figure.
          for (final (device, discarded, at) in [
            (devices.laptop, 1250, 1700000000000),
            (devices.phone, 4000, 1700000060000),
          ]) {
            final store = device.prudent;
            ok(
              await store.addBudgetReset(
                BudgetCarryOverReset(
                  id: store.newId(),
                  categoryId: books.category,
                  month: '2026-11',
                  currency: 'PLN',
                  discardedMinor: Int64(discarded),
                  createdBy: store.deviceId,
                  createdAtMs: Int64(at),
                ),
              ),
            );
          }
          await devices.sync();
        });
        final app = await LocalAppHarness.pump(
          tester,
          devices.phone,
          locale: locale,
        );
        await app.openTab(t.navSettings);
        await app.tapText(l.settingsConflicts);
        await app.tapText(l.issueResetSlotTwice);
        await app.tapReal(
          find.text(l.actionRevokeOneReset),
          wait: const Duration(milliseconds: 100),
        );

        final options = _optionTexts(tester);
        expect(options, hasLength(2));
        expect(options.toSet(), hasLength(2), reason: '$options');
        expect(
          options.where((o) => o.contains(l.choiceMadeHere)),
          hasLength(1),
          reason: '$options',
        );
        expect(
          options.where((o) => o.contains(l.choiceMadeElsewhere)),
          hasLength(1),
          reason: '$options',
        );
        for (final option in options) {
          expect(option, contains('2026-11, PLN'));
        }
        expect(
          options.singleWhere((o) => o.contains('12.50 PLN')),
          contains(l.choiceMadeElsewhere),
        );
        expect(
          options.singleWhere((o) => o.contains('40.00 PLN')),
          contains(l.choiceMadeHere),
        );
      },
    );
  }
}
