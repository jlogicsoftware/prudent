// The getting-started guide ends with the session it was started in (jlogicsoftware/prudent#78,
// ADR-196), through the real app root: the next person on this device already has accounts, and must
// not be guided through setting them up.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:prudent/app.dart';
import 'package:prudent/auth/auth_flow.dart';
import 'package:prudent/auth/identity_settings_session.dart';
import 'package:prudent/server_prudent_repository.dart';
import 'package:prudent_proto/generated/prudent/v1/accounts.pb.dart';
import 'package:prudent_ui/account/account_new.dart';
import 'package:prudent_ui/getting_started/getting_started_card.dart';
import 'package:prudent_ui/getting_started/getting_started_providers.dart';
import 'package:prudent_ui/getting_started/getting_started_stage.dart';
import 'package:prudent_ui/getting_started/getting_started_store.dart';
import 'package:prudent_ui/home_shell.dart';
import 'package:prudent_ui/notification/notification_providers.dart';
import 'package:prudent_ui/notification/reminder_notification_outcome.dart';
import 'package:prudent_ui/providers.dart';
import 'package:zen_core/zen_core.dart' hide ZenError;
import 'package:zen_identity/zen_identity.dart';
import 'package:zen_transport/zen_transport.dart';
import 'package:zen_ui_identity/zen_ui_identity.dart';

const _accounts = {
  'accounts': [
    {
      'id': 'acc',
      'name': 'Wallet',
      'type': 'ACCOUNT_TYPE_CASH',
      'isActive': true,
      'includeInOverview': true,
      'balances': [
        {'currency': 'PLN', 'amountMinor': '0'},
      ],
    },
  ],
};

/// [roles] tells two answers about one person apart: an equal one is no change of the session.
IdentityContract _person(String id, {List<String> roles = const []}) => IdentityContract(
  id: id,
  lifecycle: const IdentityLifecycleContract(state: 'active'),
  authority: AuthorityContract(roles: roles),
  createdAt: 0,
  emailVerified: true,
);

/// [signedIn] is who the server's session belongs to; an email link signs [linkFor] in.
class _Identity implements IdentityRepository {
  _Identity(this.signedIn, {this.linkFor = 'bob'});

  String? signedIn;
  final String linkFor;

  @override
  Future<ZenResult<IdentityContract?>> getCurrentIdentity() async =>
      ZenResult.ok(signedIn == null ? null : _person(signedIn!));

  @override
  Future<ZenResult<IdentityContract>> loginWithEmail({
    required String email,
    required String password,
  }) async => ZenResult.ok(_person(signedIn = email));

  @override
  Future<ZenResult<IdentityContract>> confirmEmailLink({
    required String tokenHash,
    required String type,
  }) async => ZenResult.ok(_person(signedIn = linkFor, roles: ['member']));

  @override
  Future<ZenResult<void>> logout() async {
    signedIn = null;
    return const ZenResult.ok(null);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  /// Whether the server lists one account, or none.
  var haveAccounts = true;

  /// Holds back the answer to a new account until it completes.
  Completer<void>? slowSave;

  /// Launches the app with the guide at [stage] and everybody owning one account, or none
  /// until [haveAccounts] says so.
  Future<ProviderContainer> launch(
    WidgetTester tester,
    _Identity identity, {
    GettingStartedStage stage = GettingStartedStage.active,
    Uri? openedWith,
    bool accounts = true,
  }) async {
    haveAccounts = accounts;
    tester.view
      ..physicalSize = const Size(1600, 2000)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final client = ZenClient(
      baseUrl: 'https://example.test',
      format: ZenTransportFormat.json,
      httpClient: MockClient(
        (request) async {
          final forAccounts = request.url.path == '/api/v1/accounts';
          if (forAccounts && request.method == 'POST') await slowSave?.future;
          final list = forAccounts && request.method == 'GET' && haveAccounts;
          return http.Response(
            jsonEncode(list ? _accounts : <String, Object>{}),
            200,
            headers: {'X-Zen-Transport': 'json'},
          );
        },
      ),
    );
    final container = ProviderContainer(
      overrides: [
        prudentRepositoryProvider.overrideWithValue(ServerPrudentRepository(client: client)),
        identityRepositoryProvider.overrideWithValue(identity),
        identitySettingsSession,
        gettingStartedStoreProvider.overrideWithValue(InMemoryGettingStartedStore(stage)),
        reminderNotificationSyncProvider.overrideWith(
          (ref) async => const ReminderNotificationResult(ReminderNotificationOutcome.unsupported),
        ),
        if (openedWith != null)
          authLinkProvider.overrideWithValue(ZenAuthLink.parse(openedWith)),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(container: container, child: const PrudentApp()),
    );
    await tester.pumpAndSettle();
    return container;
  }

  Future<void> signIn(WidgetTester tester, ProviderContainer container, String person) async {
    await container.read(identitySessionStoreProvider.notifier).login(person, 'x');
    await tester.pumpAndSettle();
    expect(find.byType(HomeShell), findsOneWidget);
    expect(find.text('Wallet'), findsOneWidget);
  }

  testWidgets('signing out ends it, so the next person is not guided', (tester) async {
    final container = await launch(tester, _Identity('alice'));
    expect(find.byType(GettingStartedCard), findsOneWidget);

    await container.read(identitySessionStoreProvider.notifier).logout();
    await tester.pumpAndSettle();
    expect(find.byType(AuthFlow), findsOneWidget);
    expect(container.read(gettingStartedStoreProvider).read(), GettingStartedStage.unseen);

    await signIn(tester, container, 'bob');
    expect(find.byType(GettingStartedCard), findsNothing);
  });

  testWidgets('a first account saved only after signing out does not begin it for the next person', (
    tester,
  ) async {
    final container = await launch(
      tester,
      _Identity('alice'),
      stage: GettingStartedStage.unseen,
      accounts: false,
    );
    expect(find.byType(GettingStartedCard), findsOneWidget);
    final answer = slowSave = Completer<void>();
    addTearDown(() => slowSave = null);

    await tester.tap(find.text('Add account'));
    await tester.pumpAndSettle();
    final saved = Future.value(
      tester.widget<AccountNew>(find.byType(AccountNew)).onAddAccount(
        CreateAccountRequest(name: 'Wallet'),
      ),
    ).then<void>((_) {}, onError: (_) {});
    await tester.pump();

    await container.read(identitySessionStoreProvider.notifier).logout();
    await tester.pumpAndSettle();
    haveAccounts = true;
    // The app keeps the list alice read; bob's own is what this test is about.
    container.invalidate(accountsProvider);
    await signIn(tester, container, 'bob');
    answer.complete();
    await saved;
    await tester.pumpAndSettle();

    expect(container.read(gettingStartedStoreProvider).read(), GettingStartedStage.unseen);
    expect(find.byType(GettingStartedCard), findsNothing);
  });

  testWidgets('signing out keeps a hidden guide hidden', (tester) async {
    final container = await launch(tester, _Identity('alice'), stage: GettingStartedStage.hidden);
    await container.read(identitySessionStoreProvider.notifier).logout();
    await tester.pumpAndSettle();
    expect(container.read(gettingStartedStoreProvider).read(), GettingStartedStage.hidden);
  });

  testWidgets('a session that ran out while the app was closed ends it too', (tester) async {
    final container = await launch(tester, _Identity(null));
    expect(find.byType(AuthFlow), findsOneWidget);
    await signIn(tester, container, 'bob');
    expect(find.byType(GettingStartedCard), findsNothing);
  });

  testWidgets('it is still there for the same person at the next launch', (tester) async {
    await launch(tester, _Identity('alice'));
    expect(find.byType(GettingStartedCard), findsOneWidget);
  });

  for (final (linkFor, shown) in [('bob', findsNothing), ('alice', findsOneWidget)]) {
    testWidgets('an email link for $linkFor opened in a session of alice', (tester) async {
      final container = await launch(tester, _Identity('alice', linkFor: linkFor));
      await container
          .read(identitySessionStoreProvider.notifier)
          .consumeAuthLink(Uri.parse('prudent://auth-callback?token_hash=h1&type=signup'));
      await tester.pumpAndSettle();
      expect(find.text('Wallet'), findsOneWidget);
      expect(find.byType(GettingStartedCard), shown);
    });
  }

  testWidgets('an email link that opened the app ends it, whoever was there before', (
    tester,
  ) async {
    await launch(
      tester,
      _Identity('alice'),
      openedWith: Uri.parse('https://example.test/?token_hash=h1&type=signup'),
    );
    expect(find.text('Wallet'), findsOneWidget);
    expect(find.byType(GettingStartedCard), findsNothing);
  });
}
