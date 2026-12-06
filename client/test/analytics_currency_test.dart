// The currency pick on the analytics screen and its by-category view (jlogicsoftware/prudent#103), now a
// ZenSelect in the body rather than a DropdownButton in the app bar: it is offered only when more
// than one currency is held, and choosing one re-queries for that currency — never a blend.
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prudent_ui/analytics/analytics.dart';
import 'package:prudent_ui/analytics/analytics_view.dart';
import 'package:prudent_proto/generated/prudent/v1/analytics.pb.dart';
import 'package:prudent_proto/generated/prudent/v1/categories.pb.dart';
import 'package:prudent_ui/l10n/generated/prudent_localizations.dart';
import 'package:prudent_proto/generated/prudent/v1/accounts.pb.dart';
import 'package:prudent_proto/generated/prudent/v1/settings.pb.dart';
import 'package:prudent_ui/providers.dart';
import 'package:prudent_ui/settled_figures.dart';
import 'package:zen_ui_widgets/zen_ui_widgets.dart';

class _NoSettings extends SettingsNotifier {
  @override
  Future<Settings> build() async => Settings();
}

class _NoAccounts extends AccountsNotifier {
  @override
  Future<List<Account>> build() async => const [];
}

class _FixedCategories extends CategoriesNotifier {
  @override
  Future<List<Category>> build() async => const [];
}

void main() {
  final byPeriod = <String>[];
  final byCategory = <String>[];

  setUp(() {
    byPeriod.clear();
    byCategory.clear();
  });

  Future<void> pump(WidgetTester tester, Widget screen, List<String> currencies) async {
    tester.view.physicalSize = const Size(800, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          // The currencies are given outright, but the screen waits for the accounts to be known.
          accountsProvider.overrideWith(_NoAccounts.new),
          settingsProvider.overrideWith(_NoSettings.new),
          analyticsCurrenciesProvider.overrideWithValue(currencies),
          categoriesProvider.overrideWith(_FixedCategories.new),
          spendByPeriodProvider.overrideWith((ref, params) async {
            byPeriod.add(params.currency);
            return SettledFigures(SpendByPeriodResponse());
          }),
          spendByCategoryProvider.overrideWith((ref, params) async {
            byCategory.add(params.currency);
            return SettledFigures(SpendByCategoryResponse());
          }),
        ],
        child: MaterialApp(
          localizationsDelegates: [
            ...PrudentLocalizations.localizationsDelegates,
            ...GlobalMaterialLocalizations.delegates,
            zenWidgetsLocaleDelegate,
          ],
          supportedLocales: PrudentLocalizations.supportedLocales,
          home: screen,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  group('AnalyticsScreen', () {
    testWidgets('offers a labelled currency select, starting on the first currency', (
      tester,
    ) async {
      await pump(tester, const AnalyticsScreen(), ['PLN', 'EUR']);

      final select = tester.widget<ZenSelect<String>>(find.byType(ZenSelect<String>));
      expect(select.label, 'Currency');
      expect(select.items, ['PLN', 'EUR']);
      expect(select.value, 'PLN');
      expect(byPeriod, ['PLN']);
      // The pick sits in the body, not squeezed into the app bar.
      expect(
        find.descendant(of: find.byType(AppBar), matching: find.byType(ZenSelect<String>)),
        findsNothing,
      );
    });

    testWidgets('choosing a currency loads that currency', (tester) async {
      await pump(tester, const AnalyticsScreen(), ['PLN', 'EUR']);

      tester.widget<ZenSelect<String>>(find.byType(ZenSelect<String>)).onChanged!('EUR');
      await tester.pumpAndSettle();

      expect(byPeriod, ['PLN', 'EUR']);
      expect(tester.widget<ZenSelect<String>>(find.byType(ZenSelect<String>)).value, 'EUR');
    });

    testWidgets('offers no select when only one currency is held', (tester) async {
      await pump(tester, const AnalyticsScreen(), ['PLN']);

      expect(find.byType(ZenSelect<String>), findsNothing);
      expect(byPeriod, ['PLN']);
    });
  });

  group('the by-category view', () {
    Future<void> openByCategory(WidgetTester tester, List<String> currencies) async {
      await pump(tester, const AnalyticsScreen(), currencies);
      await tester.tap(find.text('Spend by category'));
      await tester.pumpAndSettle();
    }

    testWidgets(
      'is a segment of the analytics screen, and the by-month view is the one first shown',
      (tester) async {
        await pump(tester, const AnalyticsScreen(), ['PLN']);

        expect(find.byType(ZenSegmentedControl<AnalyticsView>), findsOneWidget);
        expect(byPeriod, ['PLN']);
        expect(byCategory, isEmpty);

        await tester.tap(find.text('Spend by category'));
        await tester.pumpAndSettle();

        expect(byCategory, ['PLN']);
      },
    );

    testWidgets('shares the currency select, and choosing a currency loads that currency', (
      tester,
    ) async {
      await openByCategory(tester, ['PLN', 'EUR']);

      final select = tester.widget<ZenSelect<String>>(find.byType(ZenSelect<String>));
      expect(select.label, 'Currency');
      expect(select.value, 'PLN');
      expect(byCategory, ['PLN']);

      select.onChanged!('EUR');
      await tester.pumpAndSettle();

      expect(byCategory, ['PLN', 'EUR']);
    });

    testWidgets('keeps the currency when switching between the views', (tester) async {
      await pump(tester, const AnalyticsScreen(), ['PLN', 'EUR']);
      tester.widget<ZenSelect<String>>(find.byType(ZenSelect<String>)).onChanged!('EUR');
      await tester.pumpAndSettle();

      await tester.tap(find.text('Spend by category'));
      await tester.pumpAndSettle();

      expect(byCategory, ['EUR']);
    });

    testWidgets('offers no select when only one currency is held', (tester) async {
      await openByCategory(tester, ['PLN']);

      expect(find.byType(ZenSelect<String>), findsNothing);
    });
  });
}
