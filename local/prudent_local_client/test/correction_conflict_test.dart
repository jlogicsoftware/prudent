// Two devices that each delete the other's balance correction before either hears of it (ADR-147),
// on the real screens: both come back as conflicts that say in words what each held, a repair on
// them is refused in the app's words, and the person settles them.
import 'package:fixnum/fixnum.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prudent_local_client/l10n/generated/local_localizations.dart';
import 'package:prudent_local_client/l10n/pl_store_localizations.dart';
import 'package:prudent_local_store/prudent_local_store.dart';
import 'package:prudent_proto/generated/prudent/v1/records.pb.dart' as wire;
import 'package:prudent_ui/l10n/generated/prudent_localizations.dart';
import 'package:zen_ui_store/zen_ui_store.dart';

import 'support/ledger_setup.dart';
import 'support/local_app_harness.dart';
import 'support/two_local_devices.dart';

/// The laptop asks for 70.00 on the 5th, the phone for 50.00 on the 6th; then, apart, each deletes
/// the other's through the issue's own action.
Future<String> _oppositePicks(TwoLocalDevices devices) async {
  final books = await openBooks(devices.laptop.ledger);
  await devices.sync();
  final made = <String>[];
  for (final (ledger, target, date) in [
    (devices.laptop.ledger, 7000, '2026-11-05'),
    (devices.phone.ledger, 5000, '2026-11-06'),
  ]) {
    made.add(
      ok(
        await ledger.createCorrection(
          wire.CreateCorrectionRequest(
            accountId: books.account,
            currency: 'PLN',
            balanceMinor: Int64(target),
            date: date,
          ),
        ),
      ).id,
    );
  }
  await devices.sync();
  for (final (device, drop) in [
    (devices.laptop, made[1]),
    (devices.phone, made[0]),
  ]) {
    final issue = IntegrityRunner(device.prudent)
        .evaluate()
        .dataOrNull!
        .singleWhere((i) => i.code == 'correction.made_apart');
    ok(
      await issue.actions
          .singleWhere((a) => a.code == 'delete_correction')
          .run(drop),
    );
  }
  await devices.sync();
  return books.account;
}

void main() {
  for (final tag in ['en', 'uk', 'pl']) {
    testWidgets(
      'both corrections are conflicts shown in $tag, with the balance asked for; a repair on '
      'them is refused in words',
      (tester) async {
        final locale = Locale(tag);
        final t = lookupPrudentLocalizations(locale);
        final l = lookupLocalLocalizations(locale);
        final s = tag == 'pl'
            ? PlStoreLocalizations()
            : lookupStoreLocalizations(locale);
        final devices = await twoDevices(tester);
        await tester.runAsync(() => _oppositePicks(devices));
        final app = await LocalAppHarness.pump(
          tester,
          devices.phone,
          locale: locale,
        );
        await app.openTab(t.navSettings);
        await app.tapText(l.settingsConflicts);

        await app.tapText(l.issueCorrectionsMadeApart);
        await app.tapText(l.actionDeleteOneCorrection);
        await tester.tap(find.textContaining('2026-11-05').last);
        await app.settle();
        await app.tapReal(find.text(s.issueContinue));
        expect(find.text(s.issueFailed(l.repairUnsettled)), findsOneWidget);
        expect(
          devices.phone.prudent.records.conflicts().dataOrNull,
          hasLength(2),
        );
      },
    );
  }

  testWidgets('the person keeps one correction and leaves the other deleted', (
    tester,
  ) async {
    final t = lookupPrudentLocalizations(const Locale('en'));
    final l = lookupLocalLocalizations(const Locale('en'));
    final s = lookupStoreLocalizations(const Locale('en'));
    final devices = await twoDevices(tester);
    final account = (await tester.runAsync(() => _oppositePicks(devices)))!;
    final app = await LocalAppHarness.pump(tester, devices.phone);
    await app.openTab(t.navSettings);
    await app.tapText(l.settingsConflicts);

    for (final (date, target, keep) in [
      ('2026-11-05', '70.00 PLN', true),
      ('2026-11-06', '50.00 PLN', false),
    ]) {
      await app.tapText(l.conflictRecord('Balance correction, $date'));
      expect(find.text(l.fieldCorrectionTarget), findsOneWidget);
      expect(find.text(target), findsOneWidget);
      expect(find.text(l.fieldKeptByRepairs), findsOneWidget);
      // No store field name or message is shown as it is stored.
      expect(find.text('correction'), findsNothing);
      expect(find.text('keptByRepairs'), findsNothing);
      expect(find.textContaining('seen_minor'), findsNothing);
      await app.tapReal(find.text(keep ? s.keepThisVersion : s.keepDeleted));
    }

    expect(devices.phone.prudent.records.conflicts().dataOrNull, isEmpty);
    final balance = await app.run(
      () => devices.phone.ledger.accountBalances(account),
    );
    expect(ok(balance).minor['PLN'], 7000);
    expect(find.text(l.issueCorrectionsMadeApart), findsNothing);
  });
}
