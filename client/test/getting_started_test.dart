// The getting-started guide (jlogicsoftware/prudent#78, ADR-196): who sees it, what each step opens
// and waits for, that its ticks come from the ledger, and that hiding it lasts.
import 'package:fixnum/fixnum.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:prudent_proto/generated/prudent/v1/accounts.pb.dart';
import 'package:prudent_proto/generated/prudent/v1/budgets.pb.dart';
import 'package:prudent_proto/generated/prudent/v1/categories.pb.dart';
import 'package:prudent_proto/generated/prudent/v1/goals.pb.dart';
import 'package:prudent_proto/generated/prudent/v1/imports.pb.dart';
import 'package:prudent_proto/generated/prudent/v1/plans.pb.dart';
import 'package:prudent_proto/generated/prudent/v1/reminders.pb.dart';
import 'package:prudent_proto/generated/prudent/v1/settings.pb.dart';
import 'package:prudent_ui/account/account_new.dart';
import 'package:prudent_ui/account/add_account_form.dart';
import 'package:prudent_ui/account/settled_accounts.dart';
import 'package:prudent_ui/budget/budget_actions.dart';
import 'package:prudent_ui/budget/budget_form.dart';
import 'package:prudent_ui/budget/budget_month.dart';
import 'package:prudent_ui/category/new_category.dart';
import 'package:prudent_ui/empty_state_view.dart';
import 'package:prudent_ui/getting_started/getting_started_card.dart';
import 'package:prudent_ui/getting_started/getting_started_providers.dart';
import 'package:prudent_ui/getting_started/getting_started_screen.dart';
import 'package:prudent_ui/getting_started/getting_started_stage.dart';
import 'package:prudent_ui/getting_started/getting_started_step.dart';
import 'package:prudent_ui/getting_started/getting_started_store.dart';
import 'package:prudent_ui/getting_started/persisted_getting_started.dart';
import 'package:prudent_ui/getting_started/shared_preferences_getting_started_store.dart';
import 'package:prudent_ui/goal/goal_form.dart';
import 'package:prudent_ui/imports/import_statement_screen.dart';
import 'package:prudent_ui/l10n/generated/prudent_localizations.dart';
import 'package:prudent_ui/overview/overview.dart';
import 'package:prudent_ui/plan/plan_form.dart';
import 'package:prudent_ui/plan/settled_planned.dart';
import 'package:prudent_ui/providers.dart';
import 'package:prudent_ui/prudent_repository.dart';
import 'package:prudent_ui/settings.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zen_core/zen_core.dart';
import 'package:zen_ui_widgets/zen_ui_widgets.dart';

/// A ledger in memory. A write the guide has no business making throws, as [Fake] does.
class _Ledger extends Fake implements PrudentRepository {
  final accounts = <Account>[];
  final categories = <Category>[];
  final budgets = <Budget>[];
  final plans = <Plan>[];
  final goals = <Goal>[];
  ZenError? plansFailure;
  ZenError? budgetsFailure;

  @override
  Future<ZenResult<SettledAccounts>> listAccounts() async =>
      ZenResult.ok(SettledAccounts([...accounts]));

  @override
  Future<ZenResult<Account>> createAccount(CreateAccountRequest request) async {
    final account = _account(request.name);
    accounts.add(account);
    return ZenResult.ok(account);
  }

  @override
  Future<ZenResult<ListCategoriesResponse>> listCategories() async =>
      ZenResult.ok(ListCategoriesResponse(categories: categories));

  @override
  Future<ZenResult<ListBudgetsResponse>> listBudgets({String? month, String? categoryId}) async {
    final failure = budgetsFailure;
    return failure != null
        ? ZenResult.err(failure)
        : ZenResult.ok(ListBudgetsResponse(budgets: budgets));
  }

  @override
  Future<ZenResult<Budget>> setBudget({
    required String categoryId,
    required String month,
    required String currency,
    required SetBudgetRequest request,
  }) async {
    final budget = Budget(
      categoryId: categoryId,
      month: month,
      currency: currency,
      amountMinor: request.amountMinor,
    );
    budgets.add(budget);
    return ZenResult.ok(budget);
  }

  @override
  Future<ZenResult<ListPlansResponse>> listPlans() async {
    final failure = plansFailure;
    return failure != null
        ? ZenResult.err(failure)
        : ZenResult.ok(ListPlansResponse(plans: plans));
  }

  @override
  Future<ZenResult<ListGoalsResponse>> listGoals({GoalStatus? status}) async =>
      ZenResult.ok(ListGoalsResponse(goals: goals));

  @override
  Future<ZenResult<Settings>> getSettings() async => ZenResult.ok(Settings(mainCurrency: 'PLN'));

  @override
  Future<ZenResult<SettledPlanned<ListRemindersResponse>>> listReminders() async =>
      ZenResult.ok(SettledPlanned(ListRemindersResponse()));

  @override
  Future<ZenResult<SettledPlanned<ListOccurrencesResponse>>> listUpcomingOccurrences({
    int? days,
    String? asOf,
  }) async => ZenResult.ok(SettledPlanned(ListOccurrencesResponse()));

  @override
  Future<ZenResult<SettledPlanned<ListOccurrencesResponse>>> listOverdueOccurrences() async =>
      ZenResult.ok(SettledPlanned(ListOccurrencesResponse()));

  @override
  Future<ZenResult<ListImportSessionsResponse>> listImportSessions({
    ImportSessionState? state,
  }) async => ZenResult.ok(ListImportSessionsResponse());
}

Account _account(String name) => Account(
  id: name,
  name: name,
  isActive: true,
  includeInTotal: true,
  includeInOverview: true,
  balances: [CurrencyBalance(currency: 'PLN', amountMinor: Int64(1000))],
);

Category _category(String id, [CategoryKind kind = CategoryKind.CATEGORY_KIND_EXPENSE]) =>
    Category(id: id, title: id, kind: kind);

void main() {
  Future<ProviderContainer> pump(
    WidgetTester tester,
    _Ledger ledger, {
    GettingStartedStage stage = GettingStartedStage.unseen,
    Widget home = const OverviewScreen(),
    Locale locale = const Locale('en'),
    Size size = const Size(600, 2400),
    double textScale = 1,
    bool retries = false,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final container = ProviderContainer(
      // [retries]: null is Riverpod's own policy, which is what both apps run with.
      retry: retries ? null : (_, _) => null,
      overrides: [
        prudentRepositoryProvider.overrideWithValue(ledger),
        gettingStartedStoreProvider.overrideWithValue(InMemoryGettingStartedStore(stage)),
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
          home: home,
        ),
      ),
    );
    await tester.pumpAndSettle();
    return container;
  }

  GettingStartedStep step(WidgetTester tester, String title) => tester.widget(
    find.byWidgetPredicate((w) => w is GettingStartedStep && w.title == title),
  );

  Future<void> tapStep(WidgetTester tester, String title) async {
    await tester.tap(
      find.descendant(of: find.byType(GettingStartedStep), matching: find.text(title)),
    );
    await tester.pumpAndSettle();
  }

  group('who sees it on Overview', () {
    testWidgets('a person with no account, and only account and category can be taken', (
      tester,
    ) async {
      final ledger = _Ledger();
      await pump(tester, ledger);

      expect(find.byType(GettingStartedCard), findsOneWidget);
      expect(find.byType(EmptyStateView), findsNothing);
      expect(find.text('Start by adding an account. The other steps are optional.'), findsOneWidget);
      expect(step(tester, 'Add account').onTap, isNotNull);
      expect(step(tester, 'Add category').onTap, isNotNull);
      for (final waiting in [
        'Import a statement',
        'Set a budget',
        'New planned transaction',
        'New goal',
      ]) {
        expect(step(tester, waiting).onTap, isNull, reason: waiting);
      }
    });

    testWidgets('not a person who already has an account', (tester) async {
      await pump(tester, _Ledger()..accounts.add(_account('Bank')));
      expect(find.byType(GettingStartedCard), findsNothing);
      expect(find.text('Bank'), findsOneWidget);
    });

    testWidgets('it leaves when accounts arrive that were not added here', (tester) async {
      final ledger = _Ledger();
      final container = await pump(tester, ledger);

      ledger.accounts.add(_account('Synced'));
      container.invalidate(accountsProvider);
      await tester.pumpAndSettle();

      expect(find.byType(GettingStartedCard), findsNothing);
      expect(container.read(gettingStartedProvider), GettingStartedStage.unseen);
    });

    testWidgets('it stays, above the balances, after the first account is added', (tester) async {
      final ledger = _Ledger();
      final container = await pump(tester, ledger);

      await tapStep(tester, 'Add account');
      await tester
          .widget<AccountNew>(find.byType(AccountNew))
          .onAddAccount(CreateAccountRequest(name: 'Bank'));
      Navigator.of(tester.element(find.byType(AccountNew))).pop();
      await tester.pumpAndSettle();

      expect(container.read(gettingStartedProvider), GettingStartedStage.active);
      expect(step(tester, 'Add account').done, isTrue);
      expect(find.text('These steps are optional.'), findsOneWidget);
      expect(find.text('Bank'), findsOneWidget);
      expect(
        tester.getTopLeft(find.byType(GettingStartedCard)).dy,
        lessThan(tester.getTopLeft(find.text('Total balance')).dy),
      );
    });
  });

  testWidgets('an account added by a person who has some does not start the guide', (tester) async {
    final container = await pump(
      tester,
      _Ledger()..accounts.add(_account('Bank')),
      home: Consumer(builder: (_, ref, _) => Scaffold(body: addAccountForm(ref))),
    );
    // Listened to, as a screen under the form does, so that the form knows there is one already.
    container.listen(accountsProvider, (_, _) {});
    await tester.pumpAndSettle();
    await tester
        .widget<AccountNew>(find.byType(AccountNew))
        .onAddAccount(CreateAccountRequest(name: 'Second'));
    await tester.pumpAndSettle();
    expect(container.read(accountsProvider).value, hasLength(2));
    expect(container.read(gettingStartedProvider), GettingStartedStage.unseen);
  });

  test('ending it keeps a hidden guide hidden, on screen and in the preferences', () async {
    for (final (before, after) in [
      (GettingStartedStage.unseen, GettingStartedStage.unseen),
      (GettingStartedStage.active, GettingStartedStage.unseen),
      (GettingStartedStage.hidden, GettingStartedStage.hidden),
    ]) {
      final container = ProviderContainer(
        overrides: [
          gettingStartedStoreProvider.overrideWithValue(InMemoryGettingStartedStore(before)),
        ],
      );
      addTearDown(container.dispose);
      await container.read(gettingStartedProvider.notifier).end();
      expect(container.read(gettingStartedProvider), after);
      expect(container.read(gettingStartedStoreProvider).read(), after);

      SharedPreferences.setMockInitialValues({
        SharedPreferencesGettingStartedStore.key: before.name,
      });
      await endPersistedGettingStarted();
      final preferences = await SharedPreferences.getInstance();
      expect(SharedPreferencesGettingStartedStore(preferences).read(), after);
    }
  });

  group('hiding it', () {
    testWidgets('says where the steps are, and leaves the plain empty page', (tester) async {
      final container = await pump(tester, _Ledger());

      await tester.tap(find.widgetWithText(ZenButton, 'Hide'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      expect(find.text('You can open these steps again in Settings.'), findsOneWidget);
      expect(find.byType(GettingStartedCard), findsNothing);
      expect(find.byType(EmptyStateView), findsOneWidget);
      expect(container.read(gettingStartedStoreProvider).read(), GettingStartedStage.hidden);
      await tester.pumpAndSettle(zenMessageDuration);
    });

    testWidgets('lasts when the first account is added afterwards', (tester) async {
      final container = await pump(tester, _Ledger(), stage: GettingStartedStage.hidden);

      await tester.tap(find.widgetWithText(ZenButton, 'Add account'));
      await tester.pumpAndSettle();
      await tester
          .widget<AccountNew>(find.byType(AccountNew))
          .onAddAccount(CreateAccountRequest(name: 'Bank'));
      await tester.pumpAndSettle();

      expect(container.read(gettingStartedProvider), GettingStartedStage.hidden);
      expect(find.byType(GettingStartedCard), findsNothing);
    });

    test('is remembered across launches, and an unknown value shows the guide', () async {
      Future<ProviderContainer> launch() async {
        final container = ProviderContainer(overrides: [await loadPersistedGettingStarted()]);
        addTearDown(container.dispose);
        return container;
      }

      SharedPreferences.setMockInitialValues({});
      final first = await launch();
      expect(first.read(gettingStartedProvider), GettingStartedStage.unseen);
      await first.read(gettingStartedProvider.notifier).hide();
      expect((await launch()).read(gettingStartedProvider), GettingStartedStage.hidden);

      SharedPreferences.setMockInitialValues({SharedPreferencesGettingStartedStore.key: 'later'});
      expect((await launch()).read(gettingStartedProvider), GettingStartedStage.unseen);
    });
  });

  group('the steps', () {
    _Ledger ready() =>
        _Ledger()
          ..accounts.add(_account('Bank'))
          ..categories.add(_category('Food'));

    testWidgets('each opens the form or page the app already has', (tester) async {
      for (final (title, page) in [
        ('Add account', AccountNew),
        ('Add category', NewCategory),
        ('Import a statement', ImportStatementScreen),
        ('Set a budget', BudgetForm),
        ('New planned transaction', PlanForm),
        ('New goal', GoalForm),
      ]) {
        await pump(tester, ready(), stage: GettingStartedStage.active);
        await tapStep(tester, title);
        expect(find.byType(page), findsOneWidget, reason: title);
        await tester.pumpWidget(const SizedBox());
      }
    });

    testWidgets('a budget waits for an expense category, an import and a plan for any', (tester) async {
      final ledger = _Ledger()..accounts.add(_account('Bank'));
      final container = await pump(tester, ledger, stage: GettingStartedStage.active);
      expect(step(tester, 'Set a budget').onTap, isNull);
      expect(step(tester, 'Import a statement').onTap, isNull);
      expect(step(tester, 'New planned transaction').onTap, isNull);
      expect(step(tester, 'New goal').onTap, isNotNull);

      ledger.categories.add(_category('Salary', CategoryKind.CATEGORY_KIND_INCOME));
      container.invalidate(categoriesProvider);
      await tester.pumpAndSettle();
      expect(step(tester, 'Set a budget').onTap, isNull);
      expect(step(tester, 'Import a statement').onTap, isNotNull);
      expect(step(tester, 'New planned transaction').onTap, isNotNull);
    });

    testWidgets('a budget waits until the budgets already set are known', (tester) async {
      final ledger = ready()..budgetsFailure = const ZenUnknownError('offline');
      final container = await pump(tester, ledger, stage: GettingStartedStage.active);
      expect(step(tester, 'Set a budget').onTap, isNull);
      expect(step(tester, 'New planned transaction').onTap, isNotNull);

      ledger.budgetsFailure = null;
      container.invalidate(budgetsProvider);
      await tester.pumpAndSettle();
      expect(step(tester, 'Set a budget').onTap, isNotNull);
    });

    testWidgets('a failed read is said at once, while it is still being retried', (tester) async {
      final ledger = ready()..plansFailure = const ZenUnknownError('offline');
      final container = await pump(
        tester,
        ledger,
        stage: GettingStartedStage.active,
        retries: true,
      );
      final read = container.read(plansProvider);
      expect(read.isLoading, isTrue, reason: 'a retry has to be waiting for this to say anything');
      expect(find.text('Could not check which steps are done.'), findsOneWidget);

      // The retry that works takes the message away with no tap.
      ledger.plansFailure = null;
      ledger.plans.add(Plan(id: 'p'));
      await tester.pump(const Duration(seconds: 10));
      await tester.pumpAndSettle();
      expect(find.text('Could not check which steps are done.'), findsNothing);
      expect(step(tester, 'New planned transaction').done, isTrue);
    });

    testWidgets('a budget already set this month is not offered again', (tester) async {
      final month = BudgetMonth.of(DateTime.now());
      final ledger = ready()
        ..budgets.addAll([
          Budget(categoryId: 'Food', month: month.wire, currency: 'PLN'),
          Budget(categoryId: 'Fun', month: month.wire, currency: 'EUR'),
          Budget(categoryId: 'Rent', month: month.previous.wire, currency: 'PLN'),
        ]);
      await pump(tester, ledger, stage: GettingStartedStage.active);
      await tapStep(tester, 'Set a budget');

      final form = tester.widget<BudgetForm>(find.byType(BudgetForm));
      expect(form.month, month);
      expect(form.currency, 'PLN');
      expect(form.budgeted, {'Food'});
    });

    testWidgets('are ticked from the ledger, a budget as soon as it is set', (tester) async {
      final ledger = ready()
        ..plans.add(Plan(id: 'p'))
        ..goals.add(Goal(id: 'g'));
      final container = await pump(tester, ledger, stage: GettingStartedStage.active);
      expect(step(tester, 'Set a budget').done, isFalse);
      expect(step(tester, 'New planned transaction').done, isTrue);
      expect(step(tester, 'New goal').done, isTrue);
      expect(find.bySemanticsLabel(RegExp('Done')), findsWidgets);

      await container
          .read(budgetActionsProvider)
          .set(categoryId: 'Food', month: '2026-12', currency: 'PLN', amountMinor: Int64(100));
      await tester.pumpAndSettle();

      expect(step(tester, 'Set a budget').done, isTrue);
      expect(step(tester, 'Import a statement').done, isFalse);
      expect(find.text('All steps are done.'), findsOneWidget);
    });

    testWidgets('a failed read is said, not shown as undone, and can be tried again', (
      tester,
    ) async {
      final ledger = ready()
        ..plans.add(Plan(id: 'p'))
        ..plansFailure = const ZenUnknownError('internal detail');
      await pump(tester, ledger, stage: GettingStartedStage.active);
      expect(find.text('Could not check which steps are done.'), findsOneWidget);
      expect(find.textContaining('internal detail'), findsNothing);

      ledger.plansFailure = null;
      await tester.tap(find.widgetWithText(ZenButton, 'Try again'));
      await tester.pumpAndSettle();
      expect(find.text('Could not check which steps are done.'), findsNothing);
      expect(step(tester, 'New planned transaction').done, isTrue);
    });
  });

  testWidgets('Settings opens the steps for a person who has accounts or hid them', (tester) async {
    await pump(
      tester,
      _Ledger()..accounts.add(_account('Bank')),
      stage: GettingStartedStage.hidden,
      home: const SettingsScreen(),
    );
    await tester.tap(find.widgetWithText(ZenButton, 'Getting started'));
    await tester.pumpAndSettle();
    expect(find.byType(GettingStartedScreen), findsOneWidget);
    expect(find.byType(GettingStartedStep), findsNWidgets(6));
    expect(find.widgetWithText(ZenButton, 'Hide'), findsNothing);
  });

  testWidgets('a step that waits is read out as a button that is not available', (tester) async {
    final handle = tester.ensureSemantics();
    await pump(tester, _Ledger());
    final t = lookupPrudentLocalizations(const Locale('en'));
    expect(
      tester.getSemantics(find.text(t.goalNew)),
      isSemantics(
        label: '${t.goalNew}\n${t.gettingStartedGoalHint}',
        isButton: true,
        hasEnabledState: true,
        isEnabled: false,
        hasTapAction: false,
      ),
    );
    handle.dispose();
  });

  testWidgets('keeps a wrapped hint apart from the next step', (tester) async {
    await pump(tester, _Ledger(), size: const Size(360, 5000));
    final t = lookupPrudentLocalizations(const Locale('en'));
    final hint = tester.getRect(find.text(t.gettingStartedCategoryHint));
    final next = tester.getRect(find.text(t.importStatementTooltip));
    expect(hint.height, greaterThan(20), reason: 'the hint has to wrap for this to say anything');
    expect(next.top - hint.bottom, greaterThanOrEqualTo(12));
  });

  for (final locale in PrudentLocalizations.supportedLocales) {
    testWidgets('fits a small phone at twice the type size in $locale', (tester) async {
      await pump(
        tester,
        _Ledger(),
        locale: locale,
        size: const Size(360, 5000),
        textScale: 2,
      );
      expect(tester.takeException(), isNull);
      final t = lookupPrudentLocalizations(locale);
      final hint = tester.renderObject<RenderParagraph>(
        find.descendant(
          of: find.text(t.gettingStartedCategoryHint),
          matching: find.byType(RichText),
        ),
      );
      expect(hint.didExceedMaxLines, isFalse);
    });
  }
}
