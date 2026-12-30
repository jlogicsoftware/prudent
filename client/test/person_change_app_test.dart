// One person's session follows another's in a running app, through the real app root: nothing the first
// one's session read, chose, or asked for before it ended may reach the second (ADR-197).
import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:prudent/app.dart';
import 'package:prudent/auth/auth_flow.dart';
import 'package:prudent/auth/identity_settings_session.dart';
import 'package:prudent/auth/person_repository.dart';
import 'package:prudent_proto/generated/prudent/v1/accounts.pb.dart';
import 'package:prudent_proto/generated/prudent/v1/records.pb.dart';
import 'package:prudent_ui/getting_started/getting_started_card.dart';
import 'package:prudent_ui/getting_started/getting_started_providers.dart';
import 'package:prudent_ui/getting_started/getting_started_stage.dart';
import 'package:prudent_ui/home_shell.dart';
import 'package:prudent_ui/l10n/generated/prudent_localizations.dart';
import 'package:prudent_ui/notification/local_notification_gateway.dart';
import 'package:prudent_ui/notification/notification_permission_memory.dart';
import 'package:prudent_ui/notification/notification_providers.dart';
import 'package:prudent_ui/notification/reminder_notification.dart';
import 'package:prudent_ui/privacy/export_file_saver.dart';
import 'package:prudent_ui/privacy/privacy_actions.dart';
import 'package:prudent_ui/privacy/privacy_screen.dart';
import 'package:prudent_ui/providers.dart';
import 'package:prudent_ui/record/record_filter.dart';
import 'package:zen_core/zen_core.dart' hide ZenError;
import 'package:zen_identity/zen_identity.dart';
import 'package:zen_transport/zen_transport.dart';
import 'package:zen_ui_identity/zen_ui_identity.dart';
import 'package:zen_ui_widgets/zen_ui_widgets.dart';

import 'zen_platform_skip.dart';

const _headers = {'X-Zen-Transport': 'json'};

IdentityContract _person(String id, {AuthorityContract authority = const AuthorityContract()}) =>
    IdentityContract(
  id: id,
  lifecycle: const IdentityLifecycleContract(state: 'active'),
  authority: authority,
  createdAt: 0,
  emailVerified: true,
);

Map<String, Object> _account(String id, String name) => {
  'id': id,
  'name': name,
  'type': 'ACCOUNT_TYPE_CASH',
  'isActive': true,
  'includeInOverview': true,
  'includeInTotal': true,
  'balances': [
    {'currency': 'PLN', 'amountMinor': '10000'},
  ],
};

/// The server, as one device sees it: [person] is whose session cookie the device holds, and every
/// answer is that person's. Alice has an account, a record and a plan with a reminder; bob has nothing.
class _Server implements IdentityRepository {
  String? person = 'alice';
  final List<String> requests = [];
  List<Map<String, Object>> records = const [];

  /// Holds back the answer to a request, by `METHOD /path`.
  final Map<String, Completer<void>> held = {};

  /// Requests, by `METHOD /path`, that arrive once with an access token whose hour has run out.
  final Set<String> expired = {};

  /// Refuses a `GET` of these paths for bob.
  final Set<String> failing = {};

  int reads(String path) => times('GET $path');

  int times(String call) => requests.where((r) => r == call).length;

  Future<http.Response> handle(http.Request request) async {
    final path = request.url.path;
    final call = '${request.method} $path';
    // Decided when the request arrives, as a server does, not when its answer is let through.
    final asker = person;
    requests.add(call);
    final late = expired.remove(call);
    await held[call]?.future;
    if (asker == null || late) return _json({'code': 'unauthorized', 'message': 'no session'}, 401);
    if (asker == 'bob' && failing.contains(path)) {
      return _json({'code': 'internal', 'message': 'broken'}, 500);
    }
    if (request.method == 'POST' && path == '/api/v1/accounts') {
      return _json(_account('late', 'Late account'));
    }
    if (asker != 'alice' || request.method != 'GET') return _json(const {});
    return _json(switch (path) {
      '/api/v1/accounts' => {
        'accounts': [_account('a', 'Wallet')],
      },
      '/api/v1/records' => {'records': records},
      '/api/v1/budgets' => {
        'budgets': [
          {'categoryId': 'c', 'month': '2026-10', 'currency': 'PLN', 'amountMinor': '100'},
        ],
      },
      '/api/v1/plans' => {
        'plans': [
          {
            'id': 'p',
            'title': 'Rent',
            'reminder': {'enabled': true, 'leadDays': 1},
          },
        ],
      },
      '/api/v1/occurrences/upcoming' => {
        'occurrences': [
          {
            'id': 'o',
            'planId': 'p',
            'title': 'Rent',
            'status': 'OCCURRENCE_STATUS_PLANNED',
            'occurrenceDate': '2026-10-20',
            'currency': 'PLN',
            'amountMinor': '-100',
          },
        ],
      },
      _ => const {},
    });
  }

  http.Response _json(Object body, [int status = 200]) =>
      http.Response(jsonEncode(body), status, headers: _headers);

  @override
  Future<ZenResult<IdentityContract?>> getCurrentIdentity() async =>
      ZenResult.ok(person == null ? null : _person(person!));

  @override
  Future<ZenResult<IdentityContract>> loginWithEmail({
    required String email,
    required String password,
  }) async => ZenResult.ok(_person(person = email));

  /// The link's token names the person it was sent to. Their role is a new one, so a session that says
  /// the same person again is not the same session.
  @override
  Future<ZenResult<IdentityContract>> confirmEmailLink({
    required String tokenHash,
    required String type,
  }) async => ZenResult.ok(
    _person(person = tokenHash.split('-').first, authority: const AuthorityContract(roles: ['admin'])),
  );

  /// Renews whichever session the device holds now.
  @override
  Future<ZenResult<IdentityContract>> refreshSession() async => person == null
      ? const ZenResult.err(ZenValidationError('no session'))
      : ZenResult.ok(_person(person!));

  @override
  Future<ZenResult<void>> logout() async {
    person = null;
    return const ZenResult.ok(null);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// A device that may show notifications; [pending] is what it would show.
class _Device implements LocalNotificationGateway {
  final Map<int, ReminderNotification> pending = {};

  /// Holds back the list of what is pending, which every pass asks for first.
  Completer<void>? slow;

  @override
  bool get isSupported => true;

  @override
  Future<bool> hasPermission() async => true;

  @override
  Future<bool> requestPermission() async => true;

  @override
  Future<void> schedule(ReminderNotification notification) async =>
      pending[notification.id] = notification;

  @override
  Future<Set<int>> pendingIds() async {
    await slow?.future;
    return pending.keys.toSet();
  }

  @override
  Future<void> cancel(int id) async => pending.remove(id);
}

void main() {
  late _Server server;
  late _Device device;
  void Function() saveFile = () {};
  final t = lookupPrudentLocalizations(const Locale('en'));

  /// Time for the requests and the route transitions. Not `pumpAndSettle`: a held-back answer leaves
  /// a spinner, which never settles.
  Future<void> pass(WidgetTester tester) async {
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  /// Starts the app with [person] signed in; with [pending], on a device that still has a reminder
  /// scheduled by an earlier launch.
  Future<void> start(
    WidgetTester tester, {
    required String? person,
    bool pending = false,
    List<Map<String, Object>> records = const [],
  }) async {
    server = _Server()
      ..person = person
      ..records = records;
    device = _Device();
    if (pending) {
      await device.schedule(
        ReminderNotification(
          id: 1,
          occurrenceId: 'o',
          fireAt: DateTime(2026, 10, 19, 9),
          title: 'Planned transaction due',
          body: 'Rent',
          channelName: 'Planned transaction reminders',
        ),
      );
    }
    tester.view
      ..physicalSize = const Size(1600, 2000)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = 0.8;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpWidget(
      ProviderScope(
        // A failed read stays failed, so a test sees what is shown beside the failure.
        retry: (_, _) => null,
        overrides: [
          // As `main.dart` wires it: no repository outside a person's scope.
          serverRepositoryPerPerson(
            renewSession: server.refreshSession,
            newClient: (recoverSession) => ZenClient(
              baseUrl: 'https://example.test',
              format: ZenTransportFormat.json,
              httpClient: MockClient(server.handle),
              recoverSession: recoverSession,
            ),
          ),
          identityRepositoryProvider.overrideWithValue(server),
          identitySettingsSession,
          exportFileSaverProvider.overrideWithValue((_, _) async {
            saveFile();
            return true;
          }),
          localNotificationGatewayProvider.overrideWithValue(device),
          notificationPermissionMemoryProvider.overrideWithValue(
            InMemoryNotificationPermissionMemory(),
          ),
          reminderNotificationClockProvider.overrideWithValue(() => DateTime(2026, 10, 6)),
        ],
        child: const PrudentApp(),
      ),
    );
    await pass(tester);
  }

  /// Starts the app with alice signed in, on Overview.
  Future<void> startAsAlice(WidgetTester tester) async {
    await start(tester, person: 'alice');
    expect(find.text('Wallet'), findsWidgets);
  }

  /// The session belongs to the app, not to a person, so it is read above everything.
  IdentitySessionStore session(WidgetTester tester) => ProviderScope.containerOf(
    tester.element(find.byType(PrudentApp)),
  ).read(identitySessionStoreProvider.notifier);

  /// The providers the signed-in screens read.
  ProviderContainer screens(WidgetTester tester) =>
      ProviderScope.containerOf(tester.element(find.byType(HomeShell)));

  Future<void> logOut(WidgetTester tester) async {
    // A phone's tab bar does not fit six destinations: the last ones are behind More.
    if (find.text(t.navSettings).evaluate().isEmpty) {
      await tester.tap(find.text('More'));
      await pass(tester);
    }
    await tester.tap(find.text(t.navSettings).last);
    await pass(tester);
    await tester.tap(
      find.byWidgetPredicate((w) => w is ZenButton && w.label == t.settingsLogOut),
    );
    await pass(tester);
    expect(find.byType(AuthFlow), findsOneWidget);
  }

  Future<void> signInAsBob(WidgetTester tester) async {
    await session(tester).login('bob', 'secret');
    await pass(tester);
    expect(find.byType(HomeShell), findsOneWidget);
  }

  Future<void> openLinkOf(WidgetTester tester, String person) async {
    await session(
      tester,
    ).consumeAuthLink(Uri.parse('prudent://auth-callback?token_hash=$person-1&type=signup'));
    await pass(tester);
  }

  /// Every way bob can come after alice without the app being restarted.
  final changes = <String, Future<void> Function(WidgetTester)>{
    'after "Log out"': (tester) async {
      await logOut(tester);
      await signInAsBob(tester);
    },
    // The server stops honouring the session. Every request is refused, and the way out is "Log out".
    'after the server ended the session': (tester) async {
      server.person = null;
      screens(tester).invalidate(accountsProvider);
      await pass(tester);
      await logOut(tester);
      await signInAsBob(tester);
    },
    // The same, found by asking the server who is signed in.
    'after the session was found to be over': (tester) async {
      server.person = null;
      ProviderScope.containerOf(
        tester.element(find.byType(PrudentApp)),
      ).invalidate(identitySessionStoreProvider);
      await pass(tester);
      expect(find.byType(AuthFlow), findsOneWidget);
      await signInAsBob(tester);
    },
    'by an email link over the running session': (tester) => openLinkOf(tester, 'bob'),
  };

  for (final MapEntry(key: how, value: change) in changes.entries) {
    group(how, () {
      testWidgets('the next person sees none of the accounts', (tester) async {
        if (skipWithoutZenPlatform()) return;
        await startAsAlice(tester);

        await change(tester);

        expect(find.text('Wallet', skipOffstage: false), findsNothing);
        expect(screens(tester).read(accountsProvider).value, isEmpty);
      });

      testWidgets('nor while their own are still being read', (tester) async {
        if (skipWithoutZenPlatform()) return;
        await startAsAlice(tester);
        final wasRead = server.reads('/api/v1/accounts');

        final answer = server.held['GET /api/v1/accounts'] = Completer<void>();
        await change(tester);

        expect(server.reads('/api/v1/accounts'), greaterThan(wasRead));
        expect(find.text('Wallet', skipOffstage: false), findsNothing);
        expect(screens(tester).read(accountsProvider).value, isNull);
        answer.complete();
        await pass(tester);
        expect(screens(tester).read(accountsProvider).value, isEmpty);
      });

      testWidgets('nor when reading their own fails', (tester) async {
        if (skipWithoutZenPlatform()) return;
        await startAsAlice(tester);
        server.failing.add('/api/v1/accounts');

        await change(tester);

        expect(screens(tester).read(accountsProvider).hasError, isTrue);
        expect(screens(tester).read(accountsProvider).value, isNull);
        expect(find.text('Wallet', skipOffstage: false), findsNothing);
      });
    });
  }

  for (final MapEntry(key: how, value: change) in changes.entries) {
    testWidgets('what one person chose is not the next one\'s, $how', (tester) async {
      if (skipWithoutZenPlatform()) return;
      await startAsAlice(tester);
      screens(tester).read(recordFilterProvider.notifier).apply(RecordFilter(accountId: 'a'));
      screens(tester).read(plannedCashFlowVisibleProvider.notifier).set(false);
      await tester.tap(find.text(t.navGoals).last);
      await pass(tester);

      await change(tester);

      expect(screens(tester).read(recordFilterProvider), RecordFilter.empty);
      expect(screens(tester).read(plannedCashFlowVisibleProvider), isTrue);
      // The tab too: the next person starts on Overview.
      expect(find.byType(GettingStartedCard), findsOneWidget);
    });

    testWidgets('a write answered after the person changed reaches nobody, $how', (tester) async {
      if (skipWithoutZenPlatform()) return;
      await startAsAlice(tester);
      final answer = server.held['POST /api/v1/accounts'] = Completer<void>();
      final write = screens(
        tester,
      ).read(accountsProvider.notifier).addAccount(CreateAccountRequest(name: 'Late account'));
      await tester.pump();

      await change(tester);
      answer.complete();
      await pass(tester);

      // The server did what alice asked, so for her it is no failure either.
      await expectLater(write, completes);
      expect(screens(tester).read(accountsProvider).value, isEmpty);
      expect(find.text('Late account', skipOffstage: false), findsNothing);
      expect(tester.takeException(), isNull);
    });

    // The guide's stage is the device's and its ticks are the person's (ADR-196).
    testWidgets('the next person is guided from the start, not by the last one\'s ticks, $how', (
      tester,
    ) async {
      if (skipWithoutZenPlatform()) return;
      await startAsAlice(tester);
      await screens(tester).read(gettingStartedProvider.notifier).beginning()();
      await pass(tester);
      final done = find.byWidgetPredicate(
        (w) => w is Icon && w.semanticLabel == t.gettingStartedDone,
      );
      // The account, the budget and the plan.
      expect(done, findsNWidgets(3));

      final answer = server.held['GET /api/v1/budgets'] = Completer<void>();
      await change(tester);

      expect(screens(tester).read(gettingStartedProvider), GettingStartedStage.unseen);
      expect(find.byType(GettingStartedCard), findsOneWidget);
      expect(done, findsNothing);
      expect(screens(tester).read(budgetsProvider).value, isNull);
      answer.complete();
      await pass(tester);
      expect(done, findsNothing);
    });

    // Sent again, it would be the next person's: the cookie the device holds by then is theirs.
    testWidgets('a write refused with 401 is not sent again as the next person, $how', (
      tester,
    ) async {
      if (skipWithoutZenPlatform()) return;
      await startAsAlice(tester);
      const call = 'POST /api/v1/accounts';
      final answer = server.held[call] = Completer<void>();
      server.expired.add(call);
      final write = screens(
        tester,
      ).read(accountsProvider.notifier).addAccount(CreateAccountRequest(name: 'Late account'));
      final refused = expectLater(write, throwsA(anything));
      await tester.pump();

      await change(tester);
      answer.complete();
      await pass(tester);

      await refused;
      expect(server.times(call), 1);
      expect(screens(tester).read(accountsProvider).value, isEmpty);
    });

    testWidgets('the reminders of the person who left are not shown to the next, $how', (
      tester,
    ) async {
      if (skipWithoutZenPlatform()) return;
      await startAsAlice(tester);
      expect(device.pending.values.single.body, contains('Rent'));
      // The next person's own pass would cancel them, but it can fail.
      server.failing.add('/api/v1/plans');

      await change(tester);

      expect(device.pending, isEmpty);
    });
  }

  testWidgets('nor when the device holds the next session before the app knows', (tester) async {
    if (skipWithoutZenPlatform()) return;
    await startAsAlice(tester);
    const call = 'POST /api/v1/accounts';
    server
      ..expired.add(call)
      ..person = 'bob';

    await expectLater(
      screens(
        tester,
      ).read(accountsProvider.notifier).addAccount(CreateAccountRequest(name: 'Late account')),
      throwsA(anything),
    );

    expect(server.times(call), 1);
  });

  testWidgets('a write refused with 401 is sent again as the person who asked', (tester) async {
    if (skipWithoutZenPlatform()) return;
    await startAsAlice(tester);
    const call = 'POST /api/v1/accounts';
    server.expired.add(call);

    await screens(
      tester,
    ).read(accountsProvider.notifier).addAccount(CreateAccountRequest(name: 'Late account'));
    await pass(tester);

    expect(server.times(call), 2);
    expect(find.text('Late account', skipOffstage: false), findsWidgets);
  });

  testWidgets('signing out cancels the reminders at once, not at the next sign-in', (tester) async {
    if (skipWithoutZenPlatform()) return;
    await startAsAlice(tester);
    expect(device.pending, isNotEmpty);

    await logOut(tester);

    expect(device.pending, isEmpty);
  });

  testWidgets('a reminder pass still reading when the person changes schedules nothing', (
    tester,
  ) async {
    if (skipWithoutZenPlatform()) return;
    await startAsAlice(tester);
    final answer = server.held['GET /api/v1/occurrences/upcoming'] = Completer<void>();
    screens(tester).read(reminderScheduleRevisionProvider.notifier).bump();
    await tester.pump();
    server.failing.add('/api/v1/plans');

    await openLinkOf(tester, 'bob');
    answer.complete();
    await pass(tester);

    expect(device.pending, isEmpty);
  });

  // It has the whole list and reaches the device before the app has drawn the next person's screen, so
  // it does schedule; the cancelling has to come after it.
  testWidgets('a reminder pass that finishes just as the person changes is undone', (tester) async {
    if (skipWithoutZenPlatform()) return;
    await startAsAlice(tester);
    device.pending.clear();
    final answer = server.held['GET /api/v1/occurrences/upcoming'] = Completer<void>();
    screens(tester).read(reminderScheduleRevisionProvider.notifier).bump();
    await tester.pump();
    server.failing.add('/api/v1/plans');

    await session(
      tester,
    ).consumeAuthLink(Uri.parse('prudent://auth-callback?token_hash=bob-1&type=signup'));
    answer.complete();
    await tester.idle();
    expect(device.pending, isNotEmpty);
    await pass(tester);

    expect(device.pending, isEmpty);
  });

  // It looks the same as a launch without a network, which must not cost anyone their reminders.
  testWidgets('a launch that finds nobody signed in leaves the reminders on the device', (
    tester,
  ) async {
    if (skipWithoutZenPlatform()) return;
    await start(tester, person: null, pending: true);

    expect(find.byType(AuthFlow), findsOneWidget);
    expect(device.pending, hasLength(1));
  });

  for (final action in [t.privacyExportAction, t.privacyExportSaveAction]) {
    testWidgets('a copy of the data that arrives after the person changed goes nowhere: $action', (
      tester,
    ) async {
      if (skipWithoutZenPlatform()) return;
      await startAsAlice(tester);
      final handed = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (
        call,
      ) async {
        if (call.method == 'Clipboard.setData') handed.add('clipboard');
        return null;
      });
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      saveFile = () => handed.add('file');
      Future<void> ask() async {
        Navigator.of(tester.element(find.byType(HomeShell))).push(
          MaterialPageRoute<void>(builder: (_) => const PrivacyScreen()),
        );
        await pass(tester);
        await tester.tap(find.byWidgetPredicate((w) => w is ZenButton && w.label == action));
        await pass(tester);
      }

      // Asked for and answered while she is there, it is handed over.
      await ask();
      expect(handed, hasLength(1));
      Navigator.of(tester.element(find.byType(HomeShell, skipOffstage: false))).pop();
      await pass(tester);

      final answer = server.held['GET /api/v1/privacy/export'] = Completer<void>();
      await ask();
      await openLinkOf(tester, 'bob');
      answer.complete();
      await pass(tester);

      expect(handed, hasLength(1));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('an Undo still on screen when the person changes restores nothing', (tester) async {
    if (skipWithoutZenPlatform()) return;
    await start(tester, person: 'alice', records: [
      {'id': 'r', 'title': 'Coffee', 'date': '2026-10-04', 'accountId': 'a', 'currency': 'PLN'},
    ]);
    await tester.tap(find.text(t.navRecords).last);
    await pass(tester);
    tester
        .widget<ZenListItemActions>(
          find.ancestor(of: find.text('Coffee'), matching: find.byType(ZenListItemActions)).first,
        )
        .actions
        .singleWhere((a) => a.variant == ZenListItemActionVariant.destructive)
        .onPressed!();
    await pass(tester);
    await tester.tap(
      find.descendant(of: find.byType(AlertDialog), matching: find.byType(ZenButton)).last,
    );
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(server.times('DELETE /api/v1/records/r'), 1);
    expect(find.text(t.recordsUndo), findsOneWidget);

    await session(
      tester,
    ).consumeAuthLink(Uri.parse('prudent://auth-callback?token_hash=bob-1&type=signup'));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(find.text(t.recordsUndo));
    await pass(tester);

    expect(server.times('POST /api/v1/records'), 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a form one person left open is closed when a link signs another in', (tester) async {
    if (skipWithoutZenPlatform()) return;
    await startAsAlice(tester);
    showAdaptivePresentation<void>(
      tester.element(find.byType(HomeShell)),
      builder: (_) => const Text('alice was typing'),
    );
    await pass(tester);
    expect(find.text('alice was typing'), findsOneWidget);

    await openLinkOf(tester, 'bob');

    expect(find.text('alice was typing', skipOffstage: false), findsNothing);
    expect(find.byType(HomeShell), findsOneWidget);
  });

  testWidgets('an erasure answered after another person signed in does not sign them out', (
    tester,
  ) async {
    if (skipWithoutZenPlatform()) return;
    await startAsAlice(tester);
    final answer = server.held['POST /api/v1/privacy/erase'] = Completer<void>();
    final erasure = screens(tester).read(privacyActionsProvider).erase('alice@example.com');
    await tester.pump();

    await openLinkOf(tester, 'bob');
    answer.complete();
    await pass(tester);

    await expectLater(erasure, completes);
    expect(server.person, 'bob');
    expect(find.byType(HomeShell), findsOneWidget);
  });

  testWidgets('nor does one still cancelling the reminders when the other signed in', (
    tester,
  ) async {
    if (skipWithoutZenPlatform()) return;
    await startAsAlice(tester);
    final cancelling = device.slow = Completer<void>();
    final erasure = screens(tester).read(privacyActionsProvider).erase('alice@example.com');
    await pass(tester);

    await openLinkOf(tester, 'bob');
    cancelling.complete();
    await pass(tester);

    await expectLater(erasure, completes);
    expect(server.person, 'bob');
    expect(find.byType(HomeShell), findsOneWidget);
  });

  testWidgets('the same person signed in again by a link keeps what was read and chosen', (
    tester,
  ) async {
    if (skipWithoutZenPlatform()) return;
    await startAsAlice(tester);
    final filter = RecordFilter(accountId: 'a');
    screens(tester).read(recordFilterProvider.notifier).apply(filter);
    final before = server.requests.length;

    await openLinkOf(tester, 'alice');

    expect(server.requests.length, before);
    expect(screens(tester).read(recordFilterProvider), filter);
    expect(find.text('Wallet'), findsWidgets);
    expect(device.pending, isNotEmpty);
  });

  // The figures a change drops are found in the person's own scope.
  testWidgets('a new record still reads the balances again', (tester) async {
    if (skipWithoutZenPlatform()) return;
    await startAsAlice(tester);
    final before = server.reads('/api/v1/accounts');

    await screens(tester).read(recordsProvider.notifier).addRecord(CreateRecordRequest());
    await pass(tester);

    expect(server.reads('/api/v1/accounts'), before + 1);
  });
}
