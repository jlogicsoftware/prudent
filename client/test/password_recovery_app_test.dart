// A password-recovery link opened in a running native app, through the real app root: the session
// stays signed in and only the home widget becomes the new-password screen, so a test of that screen
// alone cannot see whether a form, dialog or page is left over it.
import 'dart:async';
import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:prudent/app.dart';
import 'package:prudent/auth/identity_settings_session.dart';
import 'package:prudent/server_prudent_repository.dart';
import 'package:prudent_ui/account/account_screen.dart';
import 'package:prudent_ui/imports/import_preview_screen.dart';
import 'package:prudent_ui/l10n/generated/prudent_localizations.dart';
import 'package:prudent_ui/notification/local_notification_gateway.dart';
import 'package:prudent_ui/notification/notification_providers.dart';
import 'package:prudent_ui/notification/reminder_notification.dart';
import 'package:prudent_ui/privacy/erase_account_form.dart';
import 'package:prudent_ui/privacy/privacy_screen.dart';
import 'package:prudent_ui/providers.dart';
import 'package:zen_core/zen_core.dart' hide ZenError;
import 'package:zen_identity/zen_identity.dart';
import 'package:zen_transport/zen_transport.dart';
import 'package:zen_ui_identity/zen_ui_identity.dart';
import 'package:zen_ui_widgets/zen_ui_widgets.dart';

import 'import_server.dart';
import 'zen_fields.dart';
import 'zen_platform_skip.dart';

const _headers = {'X-Zen-Transport': 'json'};

const _account = IdentityContract(
  id: 'u1',
  lifecycle: IdentityLifecycleContract(state: 'active'),
  authority: AuthorityContract(),
  createdAt: 0,
  emailVerified: true,
);

const _accounts = {
  'accounts': [
    {
      'id': 'acc',
      'name': 'Wallet',
      'type': 'ACCOUNT_TYPE_CASH',
      'isActive': true,
      'balances': [
        {'currency': 'PLN', 'amountMinor': '0'},
      ],
    },
  ],
};

/// Signed in from the start; accepts any email link.
class _Identity implements IdentityRepository {
  @override
  Future<ZenResult<IdentityContract?>> getCurrentIdentity() async => const ZenResult.ok(_account);

  @override
  Future<ZenResult<IdentityContract>> confirmEmailLink({
    required String tokenHash,
    required String type,
  }) async => const ZenResult.ok(_account);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// A device that can show no notification, so nothing here reaches a plugin.
class _NoNotifications implements LocalNotificationGateway {
  @override
  bool get isSupported => false;

  @override
  Future<bool> hasPermission() async => false;

  @override
  Future<bool> requestPermission() async => false;

  @override
  Future<void> schedule(ReminderNotification notification) async {}

  @override
  Future<Set<int>> pendingIds() async => const {};

  @override
  Future<void> cancel(int id) async {}
}

void main() {
  late ImportServer imports;
  late List<String> writes;
  late int accountReads;

  /// Answers every write with a conflict.
  late bool refuseWrites;

  /// Gives the user one account instead of none.
  late bool hasAccount;

  /// Holds back the answer to a write until it completes.
  Completer<void>? slowWrite;
  final t = lookupPrudentLocalizations(const Locale('en'));

  Finder button(String label) =>
      find.byWidgetPredicate((widget) => widget is ZenButton && widget.label == label);

  /// Time for the requests and the route transitions. Not `pumpAndSettle`: a spinner left over the
  /// screen never settles, and the assertions are what should say so.
  Future<void> pass(WidgetTester tester) async {
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  /// Starts the app signed in, on a window [width] wide, and opens Settings.
  Future<void> openSettings(WidgetTester tester, {required double width}) async {
    imports = ImportServer(rows: [importRow(1, amount: -1250, description: 'TEST CARD PAYMENT')]);
    writes = [];
    accountReads = 0;
    refuseWrites = false;
    hasAccount = false;
    slowWrite = null;
    tester.view
      ..physicalSize = Size(width, 2000)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    // The test font draws every glyph as a full square, about twice as wide as real type, and
    // overflows the form's buttons on the narrower sheets.
    tester.platformDispatcher.textScaleFactorTestValue = 0.8;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final client = ZenClient(
      baseUrl: 'https://example.test',
      format: ZenTransportFormat.json,
      httpClient: MockClient((request) async {
        if (request.method == 'GET' && request.url.path == '/api/v1/accounts') accountReads++;
        if (request.method != 'GET') {
          writes.add('${request.method} ${request.url.path}');
          await slowWrite?.future;
        }
        if (request.url.path.startsWith('/api/v1/import-sessions')) return imports.handle(request);
        if (request.method != 'GET' && refuseWrites) {
          return http.Response(
            jsonEncode({'code': 'conflict', 'message': 'refused'}),
            409,
            headers: _headers,
          );
        }
        if (hasAccount && request.url.path == '/api/v1/accounts') {
          return http.Response(jsonEncode(_accounts), 200, headers: _headers);
        }
        return http.Response(jsonEncode(<String, Object>{}), 200, headers: _headers);
      }),
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          prudentRepositoryProvider.overrideWithValue(ServerPrudentRepository(client: client)),
          identityRepositoryProvider.overrideWithValue(_Identity()),
          identitySettingsSession,
          localNotificationGatewayProvider.overrideWithValue(_NoNotifications()),
        ],
        child: const PrudentApp(),
      ),
    );
    await tester.pumpAndSettle();
    // Six destinations do not fit a phone's tab bar, nor a narrow window: the last ones are behind
    // More. (A browser has no recovery link to receive this way, and shows a drawer instead.)
    if (find.text(t.navSettings).evaluate().isEmpty) {
      await tester.tap(find.text('More'));
      await tester.pumpAndSettle();
    }
    await tester.tap(find.text(t.navSettings).last);
    await tester.pumpAndSettle();
  }

  /// Accounts from Settings, then the review of import session s1 above it.
  Future<void> openImport(WidgetTester tester) async {
    await tester.tap(button(t.accountsTitle));
    await tester.pumpAndSettle();
    showZenDetail<void>(
      tester.element(find.byType(AccountScreen)),
      builder: (_) => ImportPreviewScreen(sessionId: 's1', onBackToImport: () {}),
    );
    await tester.pumpAndSettle();
  }

  /// The operating system hands the running app a recovery link, as `ZenAuthLinkListener` does.
  Future<void> handOverRecoveryLink(WidgetTester tester) async {
    // It sits under every page, so a page over it leaves it off stage.
    final container = ProviderScope.containerOf(
      tester.element(find.byType(ZenAuthLinkListener, skipOffstage: false)),
    );
    await container
        .read(identitySessionStoreProvider.notifier)
        .consumeAuthLink(Uri.parse('prudent://auth-callback?token_hash=h1&type=recovery'));
  }

  Future<void> openRecoveryLink(WidgetTester tester) async {
    await handOverRecoveryLink(tester);
    await pass(tester);
  }

  /// Nothing but the new-password screen: no route is left above the app root's.
  void expectOnlySetPassword(WidgetTester tester) {
    expect(find.byType(SetPasswordScreen), findsOneWidget);
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    expect(navigator.canPop(), isFalse);
  }

  /// Opens the add-account form, presses save and leaves the answer held back.
  Future<Completer<void>> startSaving(WidgetTester tester) async {
    await openSettings(tester, width: 700);
    await tester.tap(button(t.accountsTitle));
    await tester.pumpAndSettle();
    await tester.tap(find.text(t.addAccountTooltip).last);
    await tester.pumpAndSettle();
    await tester.enterText(textInput(t.accountNameField), 'Wallet');
    final answer = slowWrite = Completer<void>();
    await tester.ensureVisible(button(t.accountAdd).last);
    await tester.tap(button(t.accountAdd).last);
    await tester.pump();
    expect(writes, ['POST /api/v1/accounts']);
    return answer;
  }

  // A form closes itself when its save answers. One that is already closing must not: a second pop
  // would take the route the set-password screen is on. The answer can arrive before the next frame,
  // with the form still mounted, or during the closing animation.
  for (final framesFirst in [false, true]) {
    testWidgets('a save answering ${framesFirst ? 'during the closing animation' : 'at once'} '
        'leaves the new-password screen', (tester) async {
      if (skipWithoutZenPlatform()) return;
      final answer = await startSaving(tester);

      await handOverRecoveryLink(tester);
      if (framesFirst) {
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 10));
      }
      answer.complete();
      await tester.idle();
      await pass(tester);

      expectOnlySetPassword(tester);
    });
  }

  testWidgets('a save answering after Cancel and the link leaves the new-password screen', (
    tester,
  ) async {
    if (skipWithoutZenPlatform()) return;
    final answer = await startSaving(tester);

    await tester.tap(button(t.cancel));
    await tester.pump();
    await handOverRecoveryLink(tester);
    answer.complete();
    await tester.idle();
    await pass(tester);

    expectOnlySetPassword(tester);
  });

  // A refusal is said in a dialog, which a page still animating out could open over whatever
  // replaced it. The correction's form is closed already; the page under it is what is closing.
  testWidgets('a refusal arriving as the gate rises opens no dialog over the new password', (
    tester,
  ) async {
    if (skipWithoutZenPlatform()) return;
    await openSettings(tester, width: 700);
    // Read when the accounts are first asked for, which is after Settings.
    hasAccount = true;
    final container = ProviderScope.containerOf(
      tester.element(find.byType(ZenAuthLinkListener, skipOffstage: false)),
    );
    container.invalidate(accountsProvider);
    await tester.tap(button(t.accountsTitle));
    await tester.pumpAndSettle();
    // A swipe on a phone and a button on a desktop, so the action itself is run.
    tester
        .widget<ZenListItemActions>(find.byType(ZenListItemActions).first)
        .actions
        .singleWhere((action) => action.label == t.accountReconcile)
        .onPressed!();
    await tester.pumpAndSettle();
    await tester.enterText(textInput(t.correctionsTrueBalanceField), '10');
    refuseWrites = true;
    final answer = slowWrite = Completer<void>();
    await tester.ensureVisible(button(t.correctionsSave));
    await tester.tap(button(t.correctionsSave));
    await tester.pumpAndSettle();
    expect(writes, ['POST /api/v1/corrections']);

    await handOverRecoveryLink(tester);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    answer.complete();
    await pass(tester);

    expectOnlySetPassword(tester);
    expect(find.byType(AlertDialog), findsNothing);
  });

  // The preview's notifier lives only as long as its screen, and the gate closes the screen. What a
  // commit still in flight wrote has to be read again all the same.
  testWidgets('a commit answering after the link still refreshes the accounts', (tester) async {
    if (skipWithoutZenPlatform()) return;
    await openSettings(tester, width: 700);
    imports
      ..accountId = 'acc'
      ..defaultExpense = 'food';
    await openImport(tester);
    final answer = slowWrite = Completer<void>();
    await tester.tap(button(t.importConfirm(1)));
    await tester.pump();
    final container = ProviderScope.containerOf(
      tester.element(find.byType(ZenAuthLinkListener, skipOffstage: false)),
    );

    await openRecoveryLink(tester);
    answer.complete();
    await pass(tester);
    final readsBefore = accountReads;
    await container.read(accountsProvider.future);

    expect(imports.count('POST /api/v1/import-sessions/s1/commit'), 1);
    expect(accountReads, readsBefore + 1);
    expectOnlySetPassword(tester);
  });

  // The same commit refused: the screen is gone, so there is nothing to tell and nothing to reload.
  testWidgets('a commit refused after the link is not an unhandled error', (tester) async {
    if (skipWithoutZenPlatform()) return;
    await openSettings(tester, width: 700);
    imports
      ..accountId = 'acc'
      ..defaultExpense = 'food';
    await openImport(tester);
    imports.failNext['POST /api/v1/import-sessions/s1/commit'] = (
      409,
      {'code': 'conflict', 'message': 'refused'},
    );
    final answer = slowWrite = Completer<void>();
    await tester.tap(button(t.importConfirm(1)));
    await tester.pump();

    await openRecoveryLink(tester);
    answer.complete();
    await pass(tester);

    expect(tester.takeException(), isNull);
    expectOnlySetPassword(tester);
  });

  // A wide window opens Privacy beside Settings, one under 720 px as a page over it; the form is a
  // dialog or a sheet by platform.
  for (final width in [1600.0, 700.0]) {
    testWidgets('a recovery link closes an open form ($width wide)', (tester) async {
      if (skipWithoutZenPlatform()) return;
      await openSettings(tester, width: width);
      await tester.tap(button(t.settingsPrivacy));
      await tester.pumpAndSettle();
      await tester.ensureVisible(button(t.privacyEraseAction));
      await tester.pumpAndSettle();
      await tester.tap(button(t.privacyEraseAction));
      await tester.pumpAndSettle();
      await tester.enterText(textInput(t.privacyEraseEmailField), 'alice@example.com');
      await tester.pump();

      await openRecoveryLink(tester);

      expectOnlySetPassword(tester);
      expect(find.byType(EraseAccountForm, skipOffstage: false), findsNothing);
      expect(find.byType(PrivacyScreen, skipOffstage: false), findsNothing);
      expect(writes, isEmpty);
    });

    // A page alone, with no dialog: it covers the app root completely on a narrow window.
    testWidgets('a recovery link closes an open page ($width wide)', (tester) async {
      if (skipWithoutZenPlatform()) return;
      await openSettings(tester, width: width);
      await tester.tap(button(t.settingsProfile));
      await tester.pumpAndSettle();
      expect(find.byType(ProfileScreen), findsOneWidget);

      await openRecoveryLink(tester);

      expectOnlySetPassword(tester);
      expect(find.byType(ProfileScreen, skipOffstage: false), findsNothing);
    });

    // The preview's own Back asks "Leave this import?" first. The gate does not ask: the new
    // password comes first, and the session is kept and found again under "Unfinished imports".
    // A confirmation that was waiting for an answer counts as not given.
    testWidgets('a recovery link closes an open import without discarding it ($width wide)', (
      tester,
    ) async {
      if (skipWithoutZenPlatform()) return;
      await openSettings(tester, width: width);
      await openImport(tester);
      await tester.tap(
        find.byWidgetPredicate(
          (widget) => widget is ZenIconButton && widget.label == t.importDiscardAction,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
      // Opening the preview asked the server for one; from here on nothing may be sent.
      writes.clear();

      await openRecoveryLink(tester);

      expectOnlySetPassword(tester);
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.byType(ImportPreviewScreen, skipOffstage: false), findsNothing);
      expect(writes, isEmpty);
    });
  }
}
