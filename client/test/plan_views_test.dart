// The plans screens (jlogicsoftware/prudent#326): the list of planned transactions, the form that
// creates and edits one with its recurrence and reminder, its detail with overdue and upcoming
// occurrences, and deleting. Driven through the real PrudentRepository over a mock HTTP server, so
// the requests the screens send are the ones asserted, not a fake's idea of them.
import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:prudent/server_prudent_repository.dart';
import 'package:prudent_proto/generated/prudent/v1/accounts.pb.dart';
import 'package:prudent_proto/generated/prudent/v1/categories.pb.dart';
import 'package:prudent_proto/generated/prudent/v1/plans.pb.dart';
import 'package:prudent_ui/l10n/generated/prudent_localizations.dart';
import 'package:prudent_ui/plan/plan_end_kind.dart';
import 'package:prudent_ui/plan/plan_figures.dart';
import 'package:prudent_ui/plan/plan_time_zones.dart';
import 'package:prudent_ui/plan/plans_screen.dart';
import 'package:prudent_ui/providers.dart';
import 'package:zen_transport/zen_transport.dart';
import 'package:zen_ui_widgets/zen_ui_widgets.dart';

import 'zen_fields.dart';
import 'zen_platform_skip.dart';

const _headers = {'X-Zen-Transport': 'json'};

Map<String, Object?> _plan(
  String id,
  String title, {
  int amount = -120000,
  String frequency = 'RECURRENCE_FREQUENCY_MONTHLY',
  int interval = 1,
  String start = '2026-10-01',
  String zone = 'Europe/Warsaw',
  Map<String, Object?> end = const {},
  bool reminder = false,
  int? lead,
  String? payee,
}) => {
  'id': id,
  'title': title,
  'amountMinor': '$amount',
  'currency': 'PLN',
  'accountId': 'acc',
  'categoryId': 'rent',
  'payee': ?payee,
  'recurrence': {
    'frequency': frequency,
    if (interval != 1 || frequency != 'RECURRENCE_FREQUENCY_ONCE') 'interval': interval,
    'startDate': start,
    'timeZone': zone,
    ...end,
  },
  'reminder': {'enabled': reminder, 'leadDays': ?lead},
};

Map<String, Object?> _occurrence(String id, String planId, String date, String status) => {
  'id': id,
  'planId': planId,
  'occurrenceDate': date,
  'status': status,
  'title': planId == 'rent' ? 'Rent' : 'Gym',
  'amountMinor': '-120000',
  'currency': 'PLN',
  'accountId': 'acc',
  'categoryId': 'rent',
};

/// A server holding some plans, answering what the plans screens read and recording what they write.
class _Server {
  _Server(this.plans, {this.overdue = const [], this.upcoming = const []});

  final List<Map<String, Object?>> plans;
  final List<Map<String, Object?>> overdue;
  final List<Map<String, Object?>> upcoming;

  final calls = <String>[];
  final bodies = <String, Map<String, Object?>>{};

  /// When set, the next plan write is refused with this status and body.
  int? refuseWith;
  String refusalCode = 'invalid';

  int count(String call) => calls.where((c) => c == call).length;

  http.Response _json(Object body, [int status = 200]) =>
      http.Response(jsonEncode(body), status, headers: _headers);

  Future<http.Response> handle(http.Request request) async {
    final path = request.url.path;
    final call = '${request.method} $path';
    calls.add(call);
    if (request.method == 'GET') {
      switch (path) {
        case '/api/v1/plans':
          return _json({'plans': plans});
        case '/api/v1/occurrences/overdue':
          return _json({'occurrences': overdue});
        case '/api/v1/occurrences/upcoming':
          return _json({'occurrences': upcoming});
        case '/api/v1/reminders':
          return _json({'reminders': []});
      }
    }
    final planPath = RegExp(r'^/api/v1/plans/([^/]+)$').firstMatch(path);
    if (request.method == 'POST' && path == '/api/v1/plans' ||
        request.method == 'PUT' && planPath != null) {
      final refusal = refuseWith;
      if (refusal != null) {
        refuseWith = null;
        return _json({'code': refusalCode, 'message': 'Server wording that must not show.'}, refusal);
      }
      final body = (jsonDecode(request.body) as Map).cast<String, Object?>();
      bodies[call] = body;
      final plan = {'id': planPath?.group(1) ?? 'new', ...body};
      if (planPath != null) {
        plans[plans.indexWhere((p) => p['id'] == planPath.group(1))] = plan;
      } else {
        plans.add(plan);
      }
      return _json(plan, request.method == 'POST' ? 201 : 200);
    }
    if (request.method == 'DELETE' && planPath != null) {
      final refusal = refuseWith;
      if (refusal != null) {
        refuseWith = null;
        return _json({'code': refusalCode, 'message': 'Server wording that must not show.'}, refusal);
      }
      plans.removeWhere((p) => p['id'] == planPath.group(1));
      return http.Response('', 204, headers: _headers);
    }
    return http.Response('unexpected $call', 500);
  }
}

class _FixedAccounts extends AccountsNotifier {
  @override
  Future<List<Account>> build() async => [
    Account(
      id: 'acc',
      name: 'Bank',
      type: AccountType.ACCOUNT_TYPE_CARD,
      isActive: true,
      balances: [CurrencyBalance(currency: 'PLN')],
    ),
  ];
}

class _FixedCategories extends CategoriesNotifier {
  @override
  Future<List<Category>> build() async => [
    Category(id: 'rent', title: 'Rent'),
    Category(id: 'fun', title: 'Fun'),
  ];
}

void main() {
  late _Server server;
  late ProviderContainer container;

  _Server standard() => _Server(
    [
      _plan('rent', 'Rent', reminder: true, lead: 2, payee: 'Landlord'),
      _plan(
        'gym',
        'Gym',
        amount: -12000,
        frequency: 'RECURRENCE_FREQUENCY_WEEKLY',
        interval: 2,
        end: {'occurrenceCount': 10},
      ),
      _plan('bonus', 'Bonus', amount: 500000, frequency: 'RECURRENCE_FREQUENCY_ONCE', start: '2026-12-24'),
    ],
    overdue: [_occurrence('o1', 'rent', '2026-11-01', 'OCCURRENCE_STATUS_OVERDUE')],
    upcoming: [
      _occurrence('o2', 'rent', '2026-12-01', 'OCCURRENCE_STATUS_PLANNED'),
      _occurrence('o3', 'gym', '2026-12-05', 'OCCURRENCE_STATUS_PLANNED'),
    ],
  );

  Future<void> pump(
    WidgetTester tester,
    _Server s, {
    double width = 800,
    Locale locale = const Locale('en'),
    String? deviceZone = 'Europe/Warsaw',
  }) async {
    server = s;
    tester.view.physicalSize = Size(width, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final client = ZenClient(
      baseUrl: 'https://example.test',
      format: ZenTransportFormat.json,
      httpClient: MockClient(s.handle),
    );
    container = ProviderContainer(
      overrides: [
        prudentRepositoryProvider.overrideWithValue(ServerPrudentRepository(client: client)),
        accountsProvider.overrideWith(_FixedAccounts.new),
        categoriesProvider.overrideWith(_FixedCategories.new),
        deviceTimeZoneProvider.overrideWith((ref) async => deviceZone),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          locale: locale,
          localizationsDelegates: [
            ...PrudentLocalizations.localizationsDelegates,
            ...GlobalMaterialLocalizations.delegates,
            zenWidgetsLocaleDelegate,
          ],
          supportedLocales: PrudentLocalizations.supportedLocales,
          home: const PlansScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  PrudentLocalizations en() => lookupPrudentLocalizations(const Locale('en'));

  /// The select whose items are of type [T], the [index]th of them.
  ZenSelect<T> select<T>(WidgetTester tester, [int index = 0]) =>
      tester.widget<ZenSelect<T>>(find.byType(ZenSelect<T>).at(index));

  group('the list', () {
    testWidgets('shows each plan with its amount, schedule and reminder in words', (tester) async {
      await pump(tester, standard());

      expect(find.text('Rent'), findsOneWidget);
      expect(find.text('Gym'), findsOneWidget);
      expect(find.text('Bonus'), findsOneWidget);
      expect(
        find.textContaining('-1200.00 PLN · Monthly, from Oct 1, 2026\nReminder: 2 days before'),
        findsOneWidget,
      );
      expect(
        find.textContaining('-120.00 PLN · Every 2 weeks, from Oct 1, 2026, 10 times in all\nNo reminder'),
        findsOneWidget,
      );
      expect(find.textContaining('5000.00 PLN · Once, on Dec 24, 2026'), findsOneWidget);
    });

    testWidgets('says so when there are no plans', (tester) async {
      await pump(tester, _Server([]));

      expect(find.text(en().plansEmpty), findsOneWidget);
    });

    testWidgets('a failed load says so and shows none of the error', (tester) async {
      server = _Server([]);
      tester.view.physicalSize = const Size(800, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final client = ZenClient(
        baseUrl: 'https://example.test',
        format: ZenTransportFormat.json,
        httpClient: MockClient((_) async => http.Response('boom', 500, headers: _headers)),
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [prudentRepositoryProvider.overrideWithValue(ServerPrudentRepository(client: client))],
          child: MaterialApp(
            localizationsDelegates: [
              ...PrudentLocalizations.localizationsDelegates,
              ...GlobalMaterialLocalizations.delegates,
            ],
            supportedLocales: PrudentLocalizations.supportedLocales,
            home: const PlansScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text(en().plansLoadError), findsOneWidget);
      expect(find.text('Try again'), findsOneWidget);
      expect(find.textContaining('boom'), findsNothing);
    });

    testWidgets('renders in Ukrainian and Polish', (tester) async {
      await pump(tester, standard(), locale: const Locale('uk'));
      expect(find.text('Заплановані транзакції'), findsOneWidget);
      expect(find.textContaining('Кожні 2 тижні'), findsOneWidget);
      expect(find.textContaining('Нагадування: За 2 дні до'), findsOneWidget);

      await pump(tester, standard(), locale: const Locale('pl'));
      expect(find.text('Planowane transakcje'), findsOneWidget);
      expect(find.textContaining('Co 2 tygodnie'), findsOneWidget);
      expect(find.textContaining('Przypomnienie: 2 dni wcześniej'), findsOneWidget);
    });
  });

  group('creating', () {
    Future<void> openForm(WidgetTester tester) async {
      await tester.tap(iconButton('New planned transaction'));
      await tester.pumpAndSettle();
    }

    testWidgets('sends a monthly plan with its reminder and goes through PlanActions', (tester) async {
      if (skipWithoutZenPlatform()) return;
      await pump(tester, _Server([]));
      final revision = container.read(reminderScheduleRevisionProvider);
      await openForm(tester);

      await tester.enterText(textInput('Title'), 'Internet');
      await tester.enterText(textInput('Amount (PLN)'), '59.90');
      // A switch row's own control: the reminder is off until asked for.
      expect(find.byType(ZenSelect<int>), findsNothing);
      tester.widget<ZenSwitchRow>(find.byType(ZenSwitchRow)).onChanged!(true);
      await tester.pumpAndSettle();
      select<int>(tester).onChanged!(7);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();

      final body = server.bodies['POST /api/v1/plans']!;
      expect(body['title'], 'Internet');
      expect(body['amountMinor'], '-5990');
      expect(body['currency'], 'PLN');
      expect(body['accountId'], 'acc');
      expect(body['categoryId'], 'rent');
      expect(body.containsKey('payee'), isFalse);
      final recurrence = body['recurrence'] as Map;
      expect(recurrence['frequency'], 'RECURRENCE_FREQUENCY_MONTHLY');
      expect(recurrence['interval'], 1);
      expect(recurrence['timeZone'], 'Europe/Warsaw');
      expect(recurrence.containsKey('untilDate'), isFalse);
      expect(recurrence.containsKey('occurrenceCount'), isFalse);
      expect(body['reminder'], {'enabled': true, 'leadDays': 7});

      // The form closed, the list shows the new plan, and the device's notifications are told.
      expect(find.text('Save'), findsNothing);
      expect(find.text('Internet'), findsOneWidget);
      expect(container.read(reminderScheduleRevisionProvider), greaterThan(revision));
      expect(server.count('GET /api/v1/plans'), 2);
    });

    testWidgets('income takes a positive sign, and a one-off plan sends no interval or end', (tester) async {
      if (skipWithoutZenPlatform()) return;
      await pump(tester, _Server([]));
      await openForm(tester);

      await tester.enterText(textInput('Title'), 'Bonus');
      await tester.enterText(textInput('Amount (PLN)'), '5000');
      await tester.tap(find.text('Income'));
      await tester.pumpAndSettle();
      select<RecurrenceFrequency>(tester).onChanged!(RecurrenceFrequency.RECURRENCE_FREQUENCY_ONCE);
      await tester.pumpAndSettle();
      expect(find.byType(ZenSelect<PlanEndKind>), findsNothing, reason: 'a one-off takes no end');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();

      final body = server.bodies['POST /api/v1/plans']!;
      expect(body['amountMinor'], '500000');
      final recurrence = body['recurrence'] as Map;
      expect(recurrence['frequency'], 'RECURRENCE_FREQUENCY_ONCE');
      expect(recurrence.containsKey('interval'), isFalse);
      expect(body['reminder'], {'enabled': false, 'leadDays': 1});
    });

    testWidgets('a repeating plan can end after a number of times or on a date', (tester) async {
      if (skipWithoutZenPlatform()) return;
      await pump(tester, _Server([]));
      await openForm(tester);

      await tester.enterText(textInput('Title'), 'Course');
      await tester.enterText(textInput('Amount (PLN)'), '10');
      select<RecurrenceFrequency>(tester).onChanged!(RecurrenceFrequency.RECURRENCE_FREQUENCY_WEEKLY);
      await tester.pumpAndSettle();
      await tester.enterText(textInput('Repeat every (number of weeks)'), '2');
      select<PlanEndKind>(tester).onChanged!(PlanEndKind.afterCount);
      await tester.pumpAndSettle();
      await tester.enterText(textInput('Number of times'), '6');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();

      final recurrence = server.bodies['POST /api/v1/plans']!['recurrence'] as Map;
      expect(recurrence['frequency'], 'RECURRENCE_FREQUENCY_WEEKLY');
      expect(recurrence['interval'], 2);
      expect(recurrence['occurrenceCount'], 6);
      expect(recurrence.containsKey('untilDate'), isFalse);
    });

    testWidgets('a repeating plan that ends on a date sends that date and no count', (tester) async {
      if (skipWithoutZenPlatform()) return;
      await pump(tester, _Server([]));
      await openForm(tester);

      await tester.enterText(textInput('Title'), 'Course');
      await tester.enterText(textInput('Amount (PLN)'), '10');
      select<PlanEndKind>(tester).onChanged!(PlanEndKind.onDate);
      await tester.pumpAndSettle();
      tester
          .widget<ZenDateField>(
            find.byWidgetPredicate((w) => w is ZenDateField && w.label == en().planUntilField),
          )
          .onChanged!(DateTime(2090, 1, 31));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();

      final recurrence = server.bodies['POST /api/v1/plans']!['recurrence'] as Map;
      expect(recurrence['untilDate'], '2090-01-31');
      expect(recurrence.containsKey('occurrenceCount'), isFalse);
    });

    testWidgets('an amount of zero, a bad interval or a missing end date is refused before anything is sent', (
      tester,
    ) async {
      if (skipWithoutZenPlatform()) return;
      await pump(tester, _Server([]));
      await openForm(tester);

      await tester.enterText(textInput('Title'), 'Rent');
      await tester.enterText(textInput('Amount (PLN)'), '0');
      await tester.enterText(textInput('Repeat every (number of months)'), '0');
      select<PlanEndKind>(tester).onChanged!(PlanEndKind.onDate);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();

      expect(find.text(en().planAmountInvalid), findsOneWidget);
      expect(find.text(en().planIntervalInvalid), findsOneWidget);
      expect(find.text(en().planUntilBeforeStart), findsOneWidget);
      expect(server.bodies, isEmpty);
    });

    testWidgets('without a device zone it asks for one rather than guessing', (tester) async {
      if (skipWithoutZenPlatform()) return;
      await pump(tester, _Server([]), deviceZone: null);
      await openForm(tester);

      await tester.enterText(textInput('Title'), 'Rent');
      await tester.enterText(textInput('Amount (PLN)'), '10');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();

      expect(find.text(en().planTimeZoneRequired), findsOneWidget);
      expect(server.bodies, isEmpty);

      select<String>(tester, 2).onChanged!('Europe/Kyiv');
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect((server.bodies['POST /api/v1/plans']!['recurrence'] as Map)['timeZone'], 'Europe/Kyiv');
    });

    testWidgets('a refusal is explained in a sentence, the form stays open and the server\'s words never show', (
      tester,
    ) async {
      if (skipWithoutZenPlatform()) return;
      await pump(tester, _Server([]));
      await openForm(tester);
      server
        ..refuseWith = 400
        ..refusalCode = 'invalid';

      await tester.enterText(textInput('Title'), 'Rent');
      await tester.enterText(textInput('Amount (PLN)'), '10');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();

      expect(find.text(en().planSaveInvalid), findsOneWidget);
      expect(find.textContaining('Server wording'), findsNothing);
      expect(textOf(tester, textInput('Title')), 'Rent', reason: 'what was typed is kept');
    });

    testWidgets('an archived category is said in words', (tester) async {
      if (skipWithoutZenPlatform()) return;
      await pump(tester, _Server([]));
      await openForm(tester);
      server
        ..refuseWith = 409
        ..refusalCode = 'conflict';

      await tester.enterText(textInput('Title'), 'Rent');
      await tester.enterText(textInput('Amount (PLN)'), '10');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();

      expect(find.text(en().planSaveCategoryArchived), findsOneWidget);
    });
  });

  group('the detail', () {
    testWidgets('shows the plan, and lists only its own overdue and upcoming occurrences', (tester) async {
      await pump(tester, standard());
      await tester.tap(find.text('Rent'));
      await tester.pumpAndSettle();

      expect(find.text('Planned transaction'), findsOneWidget);
      expect(find.text('-1200.00 PLN'), findsOneWidget);
      expect(find.text('Bank'), findsOneWidget);
      expect(find.text('Landlord'), findsOneWidget);
      expect(find.text('Monthly, from Oct 1, 2026'), findsOneWidget);
      expect(find.text('Europe/Warsaw'), findsOneWidget);
      expect(find.text('Reminder: 2 days before'), findsWidgets);
      // Its overdue occurrence and its upcoming one; the gym's is another plan's.
      expect(find.text('Nov 1, 2026'), findsOneWidget);
      expect(find.text('Dec 1, 2026'), findsOneWidget);
      expect(find.text('Dec 5, 2026'), findsNothing);
      expect(find.text('Overdue · -1200.00 PLN'), findsOneWidget);
      expect(find.text('Planned · -1200.00 PLN'), findsOneWidget);
    });

    testWidgets('an occurrence opens to be confirmed, skipped or restored', (tester) async {
      await pump(tester, standard(), width: 600);
      await tester.tap(find.text('Rent'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Nov 1, 2026'));
      await tester.pumpAndSettle();

      expect(find.text(en().occurrenceTitle), findsOneWidget);
      expect(find.text(en().occurrenceConfirm), findsOneWidget);
      expect(find.text(en().occurrenceSkip), findsOneWidget);
    });

    testWidgets('says so when nothing is overdue or due', (tester) async {
      await pump(tester, _Server([_plan('rent', 'Rent')]));
      await tester.tap(find.text('Rent'));
      await tester.pumpAndSettle();

      expect(find.text(en().planOccurrencesEmpty), findsOneWidget);
    });
  });

  group('editing', () {
    testWidgets('sends a full replacement that keeps the reminder it read', (tester) async {
      if (skipWithoutZenPlatform()) return;
      await pump(tester, standard());
      final revision = container.read(reminderScheduleRevisionProvider);
      await tester.tap(find.text('Rent'));
      await tester.pumpAndSettle();
      await tester.tap(iconButton('Edit'));
      await tester.pumpAndSettle();

      expect(find.text('Edit planned transaction'), findsOneWidget);
      expect(textOf(tester, textInput('Title')), 'Rent');
      expect(textOf(tester, textInput('Amount (PLN)')), '1200.00');
      expect(textOf(tester, textInput(en().recordsPayeeField)), 'Landlord');
      await tester.enterText(textInput('Title'), 'Flat rent');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();

      final body = server.bodies['PUT /api/v1/plans/rent']!;
      expect(body['title'], 'Flat rent');
      expect(body['amountMinor'], '-120000');
      expect(body['payee'], 'Landlord');
      expect(body['reminder'], {'enabled': true, 'leadDays': 2});
      expect((body['recurrence'] as Map)['startDate'], '2026-10-01');
      expect((body['recurrence'] as Map)['timeZone'], 'Europe/Warsaw');
      // The detail behind the form shows the edit, and the notifications are told.
      expect(find.text('Flat rent'), findsNWidgets(2), reason: 'the list and the detail beside it');
      expect(container.read(reminderScheduleRevisionProvider), greaterThan(revision));
    });

    testWidgets('keeps a count end and an interval, and clears a payee that was emptied', (tester) async {
      if (skipWithoutZenPlatform()) return;
      await pump(tester, standard());
      await tester.tap(find.text('Gym'));
      await tester.pumpAndSettle();
      await tester.tap(iconButton('Edit'));
      await tester.pumpAndSettle();

      expect(textOf(tester, textInput('Repeat every (number of weeks)')), '2');
      expect(textOf(tester, textInput('Number of times')), '10');
      await tester.enterText(textInput(en().recordsPayeeField), 'Club');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      final first = server.bodies['PUT /api/v1/plans/gym']!;
      expect(first['payee'], 'Club');
      expect((first['recurrence'] as Map)['interval'], 2);
      expect((first['recurrence'] as Map)['occurrenceCount'], 10);
      expect((first['recurrence'] as Map).containsKey('untilDate'), isFalse);

      // Emptying the payee clears it: an absent one is cleared by a full replacement.
      await tester.tap(iconButton('Edit'));
      await tester.pumpAndSettle();
      await tester.enterText(textInput(en().recordsPayeeField), '');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(server.bodies['PUT /api/v1/plans/gym']!.containsKey('payee'), isFalse);
    });

    testWidgets('a one-off income plan is edited without gaining an interval or an end', (tester) async {
      if (skipWithoutZenPlatform()) return;
      await pump(tester, standard());
      await tester.tap(find.text('Bonus'));
      await tester.pumpAndSettle();
      await tester.tap(iconButton('Edit'));
      await tester.pumpAndSettle();

      expect(find.byType(ZenSelect<PlanEndKind>), findsNothing);
      await tester.enterText(textInput('Amount (PLN)'), '6000');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();

      final body = server.bodies['PUT /api/v1/plans/bonus']!;
      expect(body['amountMinor'], '600000');
      final recurrence = body['recurrence'] as Map;
      expect(recurrence['frequency'], 'RECURRENCE_FREQUENCY_ONCE');
      expect(recurrence.containsKey('interval'), isFalse);
      expect(recurrence.containsKey('untilDate'), isFalse);
      expect(recurrence.containsKey('occurrenceCount'), isFalse);
    });

    testWidgets('switching the reminder off keeps its lead time', (tester) async {
      if (skipWithoutZenPlatform()) return;
      await pump(tester, standard());
      await tester.tap(find.text('Rent'));
      await tester.pumpAndSettle();
      await tester.tap(iconButton('Edit'));
      await tester.pumpAndSettle();

      tester.widget<ZenSwitchRow>(find.byType(ZenSwitchRow)).onChanged!(false);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();

      expect(server.bodies['PUT /api/v1/plans/rent']!['reminder'], {'enabled': false, 'leadDays': 2});
    });
  });

  group('deleting', () {
    testWidgets('asks first, then deletes and tells the notifications', (tester) async {
      await pump(tester, standard());
      final revision = container.read(reminderScheduleRevisionProvider);
      await tester.tap(find.text('Rent'));
      await tester.pumpAndSettle();

      await tester.tap(iconButton('Delete'));
      await tester.pumpAndSettle();
      expect(find.text(en().planDeleteTitle), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(server.count('DELETE /api/v1/plans/rent'), 0);

      await tester.tap(iconButton('Delete'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(en().planDeleteConfirm));
      await tester.pumpAndSettle();

      expect(server.count('DELETE /api/v1/plans/rent'), 1);
      expect(find.text('Rent'), findsNothing);
      expect(find.text(en().planGone), findsNothing, reason: 'the detail closed, it did not turn to "gone"');
      expect(find.text('Gym'), findsOneWidget);
      expect(container.read(reminderScheduleRevisionProvider), greaterThan(revision));
    });

    testWidgets('a refused delete is explained in a sentence and the plan stays', (tester) async {
      await pump(tester, standard());
      await tester.tap(find.text('Rent'));
      await tester.pumpAndSettle();
      server
        ..refuseWith = 409
        ..refusalCode = 'conflict';

      await tester.tap(iconButton('Delete'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(en().planDeleteConfirm));
      await tester.pumpAndSettle();

      expect(find.text(en().planDeleteChanged), findsOneWidget);
      expect(find.textContaining('Server wording'), findsNothing);
      await tester.tap(find.text('Okay'));
      await tester.pumpAndSettle();
      expect(find.text('Rent'), findsWidgets);
    });
  });

  group('the words', () {
    test('a schedule reads in each language, with its plural forms', () {
      final recurrence = Recurrence(
        frequency: RecurrenceFrequency.RECURRENCE_FREQUENCY_MONTHLY,
        interval: 5,
        startDate: '2027-01-31',
        timeZone: 'UTC',
        occurrenceCount: 3,
      );
      expect(
        planRecurrenceText(lookupPrudentLocalizations(const Locale('en')), recurrence, 'en'),
        'Every 5 months, from Jan 31, 2027, 3 times in all',
      );
      expect(
        planRecurrenceText(lookupPrudentLocalizations(const Locale('pl')), recurrence, 'pl'),
        'Co 5 miesięcy, od 31 sty 2027, 3 razy łącznie',
      );
      // The date's own spacing is the platform's; the plural forms are what is pinned here.
      final uk = planRecurrenceText(lookupPrudentLocalizations(const Locale('uk')), recurrence, 'uk');
      expect(uk, startsWith('Кожні 5 місяців, з '));
      expect(uk, endsWith(', 3 рази загалом'));
    });

    test('every supported lead time has a sentence in each language', () {
      for (final code in ['en', 'uk', 'pl']) {
        final t = lookupPrudentLocalizations(Locale(code));
        final words = {for (final days in planLeadDayChoices) t.planLeadTime(days)};
        expect(words, hasLength(planLeadDayChoices.length), reason: code);
      }
      expect(planLeadDayChoices, [0, 1, 2, 3, 7]);
    });

    test('the zone choices hold the device zone and the plan\'s own once, first', () {
      final options = planTimeZoneOptions(['Pacific/Honolulu', 'Europe/Warsaw', null, '']);
      expect(options.first, 'Pacific/Honolulu');
      expect(options[1], 'Europe/Warsaw');
      expect(options.where((z) => z == 'Europe/Warsaw'), hasLength(1));
    });
  });
}
