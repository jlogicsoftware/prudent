// What a person can do to a budget from the Budgets tab (jlogicsoftware/prudent#325): set, change and
// remove a category's amount for a month and currency, reset its carry-over with a note, and take a
// reset back. Driven over a repository that keeps the budgets in memory, so the screen is seen to
// read the new figures again after each write, and refusals are seen to stay in the form that was
// refused.
import 'package:fixnum/fixnum.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:prudent_proto/generated/prudent/v1/accounts.pb.dart';
import 'package:prudent_proto/generated/prudent/v1/budgets.pb.dart';
import 'package:prudent_proto/generated/prudent/v1/categories.pb.dart';
import 'package:prudent_proto/generated/prudent/v1/settings.pb.dart';
import 'package:prudent_ui/budget/budget_month.dart';
import 'package:prudent_ui/budget/budget_overview_screen.dart';
import 'package:prudent_ui/l10n/generated/prudent_localizations.dart';
import 'package:prudent_ui/prudent_repository.dart';
import 'package:prudent_ui/providers.dart';
import 'package:prudent_ui/settled_figures.dart';
import 'package:zen_core/zen_core.dart';
import 'package:zen_ui_widgets/zen_ui_widgets.dart';

import 'zen_fields.dart';
import 'zen_platform_skip.dart';

/// Budgets and resets in memory. Every other method is the framework's `Fake` behaviour: it throws,
/// so a screen that reaches for anything this suite did not give it fails loudly.
class _Books extends Fake implements PrudentRepository {
  /// category id -> amount, for the month and currency under test.
  final budgets = <String, Int64>{};
  final carryOver = <String, int>{};
  final resetMonths = <String, String>{};
  final resets = <BudgetCarryOverReset>[];
  final calls = <String>[];

  /// What the next write answers instead of succeeding.
  ZenError? refuse;

  ZenResult<T> _answer<T>(T value) => refuse == null ? ZenResult.ok(value) : ZenResult.err(refuse!);

  @override
  Future<ZenResult<SettledFigures<BudgetSummaryResponse>>> getBudgetSummary({
    required String month,
    required String currency,
  }) async {
    calls.add('summary $month $currency');
    final items = [
      for (final entry in budgets.entries)
        CategoryBudgetSummary(
          categoryId: entry.key,
          planMinor: entry.value,
          carryOverMinor: Int64(carryOver[entry.key] ?? 0),
          remainingMinor: entry.value + Int64(carryOver[entry.key] ?? 0),
          carryOverResetMonth: resetMonths[entry.key] ?? '',
        ),
    ];
    return ZenResult.ok(
      SettledFigures(BudgetSummaryResponse(month: month, currency: currency, items: items)),
    );
  }

  @override
  Future<ZenResult<Budget>> setBudget({
    required String categoryId,
    required String month,
    required String currency,
    required SetBudgetRequest request,
  }) async {
    calls.add('set $categoryId $month $currency ${request.amountMinor}');
    if (refuse != null) return _answer(Budget());
    budgets[categoryId] = request.amountMinor;
    return _answer(Budget(categoryId: categoryId, amountMinor: request.amountMinor));
  }

  @override
  Future<ZenResult<Budget>> deleteBudget({
    required String categoryId,
    required String month,
    required String currency,
  }) async {
    calls.add('delete $categoryId $month $currency');
    if (refuse != null) return _answer(Budget());
    budgets.remove(categoryId);
    return _answer(Budget());
  }

  @override
  Future<ZenResult<BudgetCarryOverReset>> resetBudgetCarryOver(
    ResetBudgetCarryOverRequest request,
  ) async {
    calls.add('reset ${request.categoryId} ${request.month} ${request.currency} "${request.note}"');
    if (refuse != null) return _answer(BudgetCarryOverReset());
    resetMonths[request.categoryId] = request.month;
    return _answer(BudgetCarryOverReset(id: 'new', categoryId: request.categoryId));
  }

  @override
  Future<ZenResult<ListBudgetCarryOverResetsResponse>> listBudgetCarryOverResets({
    String? categoryId,
    String? currency,
  }) async {
    calls.add('list resets $categoryId $currency');
    return ZenResult.ok(
      ListBudgetCarryOverResetsResponse(
        resets: [
          for (final reset in resets)
            if (reset.categoryId == categoryId) reset,
        ],
      ),
    );
  }

  @override
  Future<ZenResult<BudgetCarryOverReset>> revokeBudgetCarryOverReset(String id) async {
    calls.add('revoke $id');
    if (refuse != null) return _answer(BudgetCarryOverReset());
    resetMonths.removeWhere((_, month) => true);
    return _answer(BudgetCarryOverReset(id: id));
  }
}

class _FixedAccounts extends AccountsNotifier {
  @override
  Future<List<Account>> build() async => [
    Account(
      id: 'a',
      name: 'Wallet',
      isActive: true,
      balances: [CurrencyBalance(currency: 'PLN', amountMinor: Int64(100000))],
    ),
  ];
}

class _FixedCategories extends CategoriesNotifier {
  _FixedCategories(this._categories);
  final List<Category> _categories;

  @override
  Future<List<Category>> build() async => _categories;
}

class _FixedSettings extends SettingsNotifier {
  @override
  Future<Settings> build() async => Settings(mainCurrency: 'PLN');
}

final _food = Category(id: 'food', title: 'Food');
final _rent = Category(id: 'rent', title: 'Rent');
final _travel = Category(id: 'travel', title: 'Travel');
final _old = Category(id: 'old', title: 'Old things', archived: true);
final _salary = Category(
  id: 'salary',
  title: 'Salary',
  kind: CategoryKind.CATEGORY_KIND_INCOME,
);

void main() {
  late _Books books;
  final month = BudgetMonth.of(DateTime.now());

  Future<void> pump(
    WidgetTester tester, {
    Locale locale = const Locale('en'),
    List<Category>? categories,
  }) async {
    tester.view
      ..physicalSize = const Size(800, 2000)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          prudentRepositoryProvider.overrideWithValue(books),
          accountsProvider.overrideWith(_FixedAccounts.new),
          settingsProvider.overrideWith(_FixedSettings.new),
          categoriesProvider.overrideWith(
            () => _FixedCategories(categories ?? [_food, _rent, _travel, _old, _salary]),
          ),
        ],
        child: MaterialApp(
          locale: locale,
          localizationsDelegates: [
            ...PrudentLocalizations.localizationsDelegates,
            ...GlobalMaterialLocalizations.delegates,
            zenWidgetsLocaleDelegate,
          ],
          supportedLocales: PrudentLocalizations.supportedLocales,
          home: const BudgetOverviewScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Finder button(String label) =>
      find.byWidgetPredicate((widget) => widget is ZenButton && widget.label == label);

  Future<void> press(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  /// Opens the actions menu on [title]'s card and chooses [action].
  Future<void> choose(WidgetTester tester, String title, String action) async {
    final card = find.ancestor(of: find.text(title), matching: find.byType(Card));
    await tester.tap(find.descendant(of: card, matching: find.byTooltip('Budget actions')));
    await tester.pumpAndSettle();
    await tester.tap(find.text(action).last);
    await tester.pumpAndSettle();
  }

  setUp(() => books = _Books());

  testWidgets('sets a budget for a category that has none, in the month and currency shown', (
    tester,
  ) async {
    if (skipWithoutZenPlatform()) return;
    await pump(tester);
    expect(find.text('Food'), findsNothing);

    await press(tester, iconButton('Set a budget'));
    final select = tester.widget<ZenSelect<Category>>(find.byType(ZenSelect<Category>));
    select.onChanged!(select.items.firstWhere((c) => c.id == 'food'));
    await tester.pumpAndSettle();
    await tester.enterText(textInput('Budget amount (PLN)'), '300.5');
    await press(tester, button('Save'));

    expect(books.calls, contains('set food ${month.wire} PLN 30050'));
    // The dialog is gone and the month is read again, so the new budget is on the screen.
    expect(find.text('Budget amount (PLN)'), findsNothing);
    expect(find.text('Food'), findsOneWidget);
    expect(find.text('300.50 PLN'), findsWidgets);
  });

  testWidgets('offers only active expense categories without a budget in the month', (tester) async {
    if (skipWithoutZenPlatform()) return;
    books.budgets['rent'] = Int64(50000);
    await pump(tester);

    await press(tester, iconButton('Set a budget'));
    final select = tester.widget<ZenSelect<Category>>(find.byType(ZenSelect<Category>));

    // Rent has one already (setting it would replace its amount unseen), Old things is archived and
    // takes no new budget (ADR-047), Salary is income.
    expect(select.items.map((c) => c.id), unorderedEquals(['food', 'travel']));
  });

  testWidgets('says there is nothing to budget when every category is taken', (tester) async {
    if (skipWithoutZenPlatform()) return;
    await pump(tester, categories: [_old, _salary]);

    await press(tester, iconButton('Set a budget'));

    expect(find.byType(ZenSelect<Category>), findsNothing);
    expect(find.textContaining('no category left to budget'), findsOneWidget);
    expect(tester.widget<ZenButton>(button('Save')).onPressed, isNull);
  });

  testWidgets('refuses an empty or zero amount before asking the server', (tester) async {
    if (skipWithoutZenPlatform()) return;
    await pump(tester);

    await press(tester, iconButton('Set a budget'));
    final select = tester.widget<ZenSelect<Category>>(find.byType(ZenSelect<Category>));
    select.onChanged!(select.items.first);
    await tester.pumpAndSettle();
    await press(tester, button('Save'));
    expect(find.text('Enter an amount above zero'), findsOneWidget);

    await tester.enterText(textInput('Budget amount (PLN)'), '0');
    await press(tester, button('Save'));
    expect(find.text('Enter an amount above zero'), findsOneWidget);
    expect(books.calls.where((c) => c.startsWith('set')), isEmpty);
  });

  testWidgets('changes the amount of a budget, starting from the one it has', (tester) async {
    if (skipWithoutZenPlatform()) return;
    books.budgets['food'] = Int64(30000);
    await pump(tester);

    await choose(tester, 'Food', 'Change amount');
    expect(textOf(tester, textInput('Budget amount (PLN)')), '300.00');
    await tester.enterText(textInput('Budget amount (PLN)'), '450');
    await press(tester, button('Save'));

    expect(books.calls, contains('set food ${month.wire} PLN 45000'));
    expect(find.text('450.00 PLN'), findsWidgets);
  });

  testWidgets('keeps the form open and says why when the budget is refused', (tester) async {
    if (skipWithoutZenPlatform()) return;
    await pump(tester);
    await press(tester, iconButton('Set a budget'));
    final select = tester.widget<ZenSelect<Category>>(find.byType(ZenSelect<Category>));
    select.onChanged!(select.items.first);
    await tester.pumpAndSettle();
    await tester.enterText(textInput('Budget amount (PLN)'), '10');
    books.refuse = ZenConflictError(
      'Category 3f2b-internal is archived.',
      internalData: const {'code': 'conflict'},
    );
    await press(tester, button('Save'));

    final t = lookupPrudentLocalizations(const Locale('en'));
    expect(find.text(t.budgetSaveArchived), findsOneWidget);
    expect(find.textContaining('internal'), findsNothing);
    expect(find.text('Budget amount (PLN)'), findsOneWidget, reason: 'the form closed');
  });

  testWidgets('removes a budget only after it is confirmed', (tester) async {
    if (skipWithoutZenPlatform()) return;
    books.budgets['food'] = Int64(30000);
    await pump(tester);

    await choose(tester, 'Food', 'Remove budget');
    expect(find.text('Remove this budget?'), findsOneWidget);
    await tester.tap(button('Cancel'));
    await tester.pumpAndSettle();
    expect(books.calls.where((c) => c.startsWith('delete')), isEmpty);
    expect(find.text('Food'), findsOneWidget);

    await choose(tester, 'Food', 'Remove budget');
    await tester.tap(button('Remove'));
    await tester.pumpAndSettle();

    expect(books.calls, contains('delete food ${month.wire} PLN'));
    expect(find.text('Food'), findsNothing);
  });

  testWidgets('says why a removal was refused, in a sentence of its own', (tester) async {
    if (skipWithoutZenPlatform()) return;
    books.budgets['food'] = Int64(30000);
    await pump(tester);

    books.refuse = ZenNotFoundError(
      'Budget 3f2b-internal not found.',
      internalData: const {'code': 'not_found'},
    );
    await choose(tester, 'Food', 'Remove budget');
    await tester.tap(button('Remove'));
    await tester.pumpAndSettle();

    final t = lookupPrudentLocalizations(const Locale('en'));
    expect(find.text(t.budgetRemoveGone), findsOneWidget);
    expect(find.textContaining('internal'), findsNothing);
  });

  testWidgets('resets a carry-over from the month shown, with a note', (tester) async {
    if (skipWithoutZenPlatform()) return;
    books
      ..budgets['food'] = Int64(30000)
      ..carryOver['food'] = 12500;
    await pump(tester);

    await choose(tester, 'Food', 'Reset carry-over');
    expect(find.text('Reset carry-over: Food'), findsOneWidget);
    expect(find.text('This discards a carry-over of 125.00 PLN.'), findsOneWidget);
    await tester.enterText(textInput('Note (optional)'), '  new year  ');
    await press(tester, button('Reset'));

    expect(books.calls, contains('reset food ${month.wire} PLN "new year"'));
    // Read again, the card names the reset behind its figure.
    expect(find.textContaining('Carry-over reset from'), findsOneWidget);
  });

  testWidgets('offers taking a reset back, not a second reset, from the month it was made', (
    tester,
  ) async {
    if (skipWithoutZenPlatform()) return;
    books
      ..budgets['food'] = Int64(30000)
      ..resetMonths['food'] = month.wire;
    await pump(tester);

    final card = find.ancestor(of: find.text('Food'), matching: find.byType(Card));
    await tester.tap(find.descendant(of: card, matching: find.byTooltip('Budget actions')));
    await tester.pumpAndSettle();

    expect(find.text('Take reset back'), findsOneWidget);
    expect(find.text('Reset carry-over'), findsNothing);
  });

  testWidgets('offers both when the reset in effect is of an earlier month', (tester) async {
    if (skipWithoutZenPlatform()) return;
    books
      ..budgets['food'] = Int64(30000)
      ..resetMonths['food'] = month.previous.wire;
    await pump(tester);

    final card = find.ancestor(of: find.text('Food'), matching: find.byType(Card));
    await tester.tap(find.descendant(of: card, matching: find.byTooltip('Budget actions')));
    await tester.pumpAndSettle();

    expect(find.text('Take reset back'), findsOneWidget);
    expect(find.text('Reset carry-over'), findsOneWidget);
  });

  testWidgets('takes a reset back, showing what it discarded and the note first', (tester) async {
    if (skipWithoutZenPlatform()) return;
    books
      ..budgets['food'] = Int64(30000)
      ..resetMonths['food'] = month.wire
      ..resets.addAll([
        BudgetCarryOverReset(
          id: 'old-one',
          categoryId: 'food',
          month: month.wire,
          currency: 'PLN',
          discardedMinor: Int64(500),
          revokedAtMs: Int64(1),
        ),
        BudgetCarryOverReset(
          id: 'live',
          categoryId: 'food',
          month: month.wire,
          currency: 'PLN',
          discardedMinor: Int64(-7000),
          note: 'fresh start',
        ),
      ]);
    await pump(tester);

    await choose(tester, 'Food', 'Take reset back');
    expect(find.text('The reset discarded -70.00 PLN.'), findsOneWidget);
    expect(find.text('Note: fresh start'), findsOneWidget);
    await press(tester, button('Take back'));

    // The entry in effect, not the one already revoked.
    expect(books.calls, contains('revoke live'));
    expect(find.textContaining('Carry-over reset from'), findsNothing);
  });

  testWidgets('has nothing to take back when the reset is no longer in effect', (tester) async {
    if (skipWithoutZenPlatform()) return;
    books
      ..budgets['food'] = Int64(30000)
      ..resetMonths['food'] = month.wire;
    await pump(tester);

    await choose(tester, 'Food', 'Take reset back');

    expect(find.textContaining('No reset is in effect'), findsOneWidget);
    expect(tester.widget<ZenButton>(button('Take back')).onPressed, isNull);
    expect(books.calls.where((c) => c.startsWith('revoke')), isEmpty);
  });

  for (final language in ['uk', 'pl']) {
    testWidgets('the forms and menu are in $language', (tester) async {
      if (skipWithoutZenPlatform()) return;
      books.budgets['food'] = Int64(30000);
      final t = lookupPrudentLocalizations(Locale(language));
      await pump(tester, locale: Locale(language));

      await tester.tap(find.byTooltip(t.budgetActions));
      await tester.pumpAndSettle();
      expect(find.text(t.budgetActionEdit), findsOneWidget);
      expect(find.text(t.budgetActionRemove), findsOneWidget);
      expect(find.text(t.budgetActionReset), findsOneWidget);
      await tester.tap(find.text(t.budgetActionReset));
      await tester.pumpAndSettle();
      expect(find.text(t.budgetResetTitle('Food')), findsOneWidget);
      expect(find.text(t.budgetResetConfirm), findsOneWidget);
    });
  }

  test('every budget sentence is written in each language, not left in English', () {
    List<String> sentences(String language) {
      final t = lookupPrudentLocalizations(Locale(language));
      return [
        t.budgetAdd,
        t.budgetAddTitle,
        t.budgetEditTitle,
        t.budgetCategoryField,
        t.budgetAmountField,
        t.budgetAmountInvalid,
        t.budgetNoCategories,
        t.budgetNoteField,
        t.budgetSave,
        t.budgetActions,
        t.budgetActionEdit,
        t.budgetActionRemove,
        t.budgetActionReset,
        t.budgetActionRevoke,
        t.budgetRemoveTitle,
        t.budgetRemoveConfirm('Food', 'March 2026', 'PLN'),
        t.budgetRemoveAction,
        t.budgetResetTitle('Food'),
        t.budgetResetExplain('March 2026', 'PLN'),
        t.budgetResetDiscards('1.00 PLN'),
        t.budgetResetConfirm,
        t.budgetRevokeTitle('Food'),
        t.budgetRevokeExplain('March 2026'),
        t.budgetRevokeDiscarded('1.00 PLN'),
        t.budgetRevokeNote('why'),
        t.budgetRevokeNone,
        t.budgetRevokeConfirm,
        t.budgetResetsLoadError,
        t.budgetInConflict,
        t.budgetChanged,
        t.budgetCategoryGone,
        t.budgetSaveInvalid,
        t.budgetSaveArchived,
        t.budgetSaveUnanswered,
        t.budgetSaveFailed,
        t.budgetRemoveGone,
        t.budgetRemoveUnanswered,
        t.budgetRemoveFailed,
        t.budgetResetInvalid,
        t.budgetResetAlready,
        t.budgetResetUnsettled,
        t.budgetResetUnanswered,
        t.budgetResetFailed,
        t.budgetRevokeAlready,
        t.budgetRevokeGone,
        t.budgetRevokeUnanswered,
        t.budgetRevokeFailed,
      ];
    }

    final english = sentences('en');
    for (final language in ['uk', 'pl']) {
      final translated = sentences(language);
      for (var i = 0; i < english.length; i++) {
        expect(translated[i], isNot(english[i]), reason: '$language: ${english[i]}');
      }
    }
  });
}
