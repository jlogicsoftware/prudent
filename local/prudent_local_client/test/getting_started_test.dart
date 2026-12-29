// The getting-started guide in Prudent Local (jlogicsoftware/prudent#78, ADR-195): over a real,
// empty store it comes after the security notice, writes nothing by itself, and offers the move of a
// server account for exactly as long as the store can still take one.
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prudent_local_client/l10n/generated/local_localizations.dart';
import 'package:prudent_local_client/screens/first_run_notice.dart';
import 'package:prudent_local_client/screens/move_in_screen.dart';
import 'package:prudent_local_store/prudent_local_store.dart' show MoveIn;
import 'package:prudent_ui/getting_started/getting_started_card.dart';
import 'package:prudent_ui/l10n/generated/prudent_localizations.dart';

import 'support/ledger_setup.dart';
import 'support/local_app_harness.dart';

void main() {
  final t = lookupPrudentLocalizations(const Locale('en'));
  final l = lookupLocalLocalizations(const Locale('en'));

  testWidgets('the security notice comes first, then the guide, and the store stays empty', (
    tester,
  ) async {
    final phone = (await twoDevices(tester)).phone;
    final harness = await LocalAppHarness.pump(tester, phone, firstRunSeen: false);
    expect(find.byType(FirstRunNotice), findsOneWidget);
    expect(find.byType(GettingStartedCard), findsNothing);

    await harness.tapText(l.firstRunNotNow);
    expect(find.byType(GettingStartedCard), findsOneWidget);
    expect(find.text(t.gettingStartedCheckFailed), findsNothing);
    expect(MoveIn(phone.prudent).possible, isTrue);

    await harness.tapText(l.moveInTitle);
    expect(find.byType(MoveInScreen), findsOneWidget);
  });

  testWidgets('the move is no longer offered once the store holds anything', (tester) async {
    final phone = (await twoDevices(tester)).phone;
    final harness = await LocalAppHarness.pump(tester, phone);
    expect(find.text(l.gettingStartedMoveInHint), findsOneWidget);

    // Categories only: still no account, so the guide itself stays.
    await harness.run(() => phone.ledger.startFresh());
    await harness.settle();
    expect(find.byType(GettingStartedCard), findsOneWidget);
    expect(find.text(l.gettingStartedMoveInHint), findsNothing);
  });

  testWidgets('accounts that arrive without being added here end the guide', (tester) async {
    final phone = (await twoDevices(tester)).phone;
    final harness = await LocalAppHarness.pump(tester, phone);
    expect(find.byType(GettingStartedCard), findsOneWidget);

    await harness.run(() => openBooks(phone.ledger));
    await harness.settle();
    expect(find.byType(GettingStartedCard), findsNothing);
  });
}
