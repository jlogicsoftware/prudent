// Deleting everything, through the real app root (M0, jlogicsoftware/prudent#48, ADR-071): the form
// is an overlay, and the sign-out that follows only swaps what is under it, so a test that pumps the
// form or its screen alone cannot see whether it is left over the sign-in page.
import 'dart:async';
import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:prudent/app.dart';
import 'package:prudent/auth/auth_flow.dart';
import 'package:prudent/auth/identity_settings_session.dart';
import 'package:prudent/server_prudent_repository.dart';
import 'package:prudent_ui/l10n/generated/prudent_localizations.dart';
import 'package:prudent_ui/notification/local_notification_gateway.dart';
import 'package:prudent_ui/notification/notification_providers.dart';
import 'package:prudent_ui/notification/reminder_notification.dart';
import 'package:prudent_ui/privacy/erase_account_form.dart';
import 'package:prudent_ui/privacy/privacy_screen.dart';
import 'package:prudent_ui/providers.dart';
import 'package:prudent_ui/splash_screen.dart';
import 'package:zen_core/zen_core.dart' hide ZenError;
import 'package:zen_identity/zen_identity.dart';
import 'package:zen_transport/zen_transport.dart';
import 'package:zen_ui_identity/zen_ui_identity.dart';
import 'package:zen_ui_widgets/zen_ui_widgets.dart';

import 'zen_fields.dart';
import 'zen_platform_skip.dart';

const _headers = {'X-Zen-Transport': 'json'};

/// Signed in until [logout] is called; [logout] answers when [signOutAnswer] does.
class _Identity implements IdentityRepository {
  int logouts = 0;
  Completer<void>? signOutAnswer;

  @override
  Future<ZenResult<IdentityContract?>> getCurrentIdentity() async => const ZenResult.ok(
    IdentityContract(
      id: 'u1',
      lifecycle: IdentityLifecycleContract(state: 'active'),
      authority: AuthorityContract(),
      createdAt: 0,
      emailVerified: true,
    ),
  );

  @override
  Future<ZenResult<void>> logout() async {
    logouts++;
    await signOutAnswer?.future;
    return const ZenResult.ok(null);
  }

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
  late _Identity identity;
  late int erasures;
  final t = lookupPrudentLocalizations(const Locale('en'));

  Finder button(String label) =>
      find.byWidgetPredicate((widget) => widget is ZenButton && widget.label == label);

  /// Time for the requests and the route transitions. Not `pumpAndSettle`: a button left spinning
  /// never settles, and the assertions below are what should say so.
  Future<void> pass(WidgetTester tester) async {
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  /// Starts the app signed in, on a window [width] wide, and opens Settings. The server accepts
  /// every request.
  Future<void> openSettings(WidgetTester tester, {required double width}) async {
    identity = _Identity();
    erasures = 0;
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
        if (request.url.path == '/api/v1/privacy/erase') erasures++;
        return http.Response(jsonEncode(<String, Object>{}), 200, headers: _headers);
      }),
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          prudentRepositoryProvider.overrideWithValue(ServerPrudentRepository(client: client)),
          identityRepositoryProvider.overrideWithValue(identity),
          identitySettingsSession,
          localNotificationGatewayProvider.overrideWithValue(_NoNotifications()),
        ],
        child: const PrudentApp(),
      ),
    );
    await tester.pumpAndSettle();
    // Six destinations do not fit a phone's tab bar, nor a narrow window: the last ones are behind More.
    // (A browser shows a drawer instead, so the narrow cases are not for a suite compiled for the web.)
    if (find.text(t.navSettings).evaluate().isEmpty) {
      await tester.tap(find.text('More'));
      await tester.pumpAndSettle();
    }
    await tester.tap(find.text(t.navSettings).last);
    await tester.pumpAndSettle();
  }

  /// Opens the confirmation form the way a person does: Settings, Privacy and data, Delete my data.
  Future<void> openForm(WidgetTester tester, {required double width}) async {
    await openSettings(tester, width: width);
    await tester.tap(button(t.settingsPrivacy));
    await tester.pumpAndSettle();
    await tester.ensureVisible(button(t.privacyEraseAction));
    await tester.pumpAndSettle();
    await tester.tap(button(t.privacyEraseAction));
    await tester.pumpAndSettle();
    await tester.enterText(textInput(t.privacyEraseEmailField), 'alice@example.com');
    await tester.pump();
  }

  // A wide window opens Privacy beside Settings, one under 720 px as a page over it; the form is
  // opened from either.
  for (final width in [1600.0, 700.0]) {
    testWidgets('after deletion nothing is left over the sign-in page ($width wide)', (tester) async {
      if (skipWithoutZenPlatform()) return;
      await openForm(tester, width: width);

      await tester.tap(button(t.privacyEraseConfirm));
      await pass(tester);

      expect(erasures, 1);
      expect(identity.logouts, 1);
      expect(find.byType(AuthFlow), findsOneWidget);
      // Not merely covered: neither the form nor the page it was opened from is in the tree at all.
      expect(find.byType(EraseAccountForm, skipOffstage: false), findsNothing);
      expect(find.byType(PrivacyScreen, skipOffstage: false), findsNothing);
    });
  }

  // The same holds for any way out of the session, not only erasure.
  testWidgets('logging out from the profile page leaves nothing over the sign-in page', (
    tester,
  ) async {
    if (skipWithoutZenPlatform()) return;
    await openSettings(tester, width: 700);
    await tester.tap(button(t.settingsProfile));
    await tester.pumpAndSettle();

    // The profile page's own button, in jZen's wording; Settings' says "Log out".
    await tester.tap(find.text('Log Out'));
    await pass(tester);

    expect(identity.logouts, 1);
    expect(find.byType(AuthFlow), findsOneWidget);
    expect(find.byType(ProfileScreen, skipOffstage: false), findsNothing);
  });

  testWidgets('the form does not wait for sign-out to answer before it closes', (
    tester,
  ) async {
    if (skipWithoutZenPlatform()) return;
    await openForm(tester, width: 1600);
    final answer = identity.signOutAnswer = Completer<void>();

    await tester.tap(button(t.privacyEraseConfirm));
    await pass(tester);

    expect(identity.logouts, 1);
    expect(find.byType(SplashScreen), findsOneWidget);
    expect(find.byType(EraseAccountForm), findsNothing);

    answer.complete();
    await pass(tester);
    expect(find.byType(AuthFlow), findsOneWidget);
    expect(find.byType(EraseAccountForm), findsNothing);
  });
}
