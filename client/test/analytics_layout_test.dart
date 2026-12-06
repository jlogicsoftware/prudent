// The analytics screen on a wide and a narrow window (jlogicsoftware/prudent#194): its content sits
// in a bounded column, the legend's rows are divided, and its text is no smaller than the body.
import 'package:fixnum/fixnum.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prudent_ui/analytics/analytics.dart';
import 'package:prudent_ui/content_width.dart';
import 'package:prudent_ui/analytics/analytics_view.dart';
import 'package:prudent_ui/analytics/bar_chart_painter.dart';
import 'package:prudent_ui/analytics/legend_row.dart';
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

class _Categories extends CategoriesNotifier {
  @override
  Future<List<Category>> build() async => [
    Category(id: 'a', title: 'Food', colorArgb: 0xFF2E7D32),
    Category(id: 'b', title: 'Rent', colorArgb: 0xFF1565C0),
    Category(id: 'c', title: 'Travel', colorArgb: 0xFFC62828),
  ];
}

void main() {
  Future<void> pump(
    WidgetTester tester,
    double width, {
    ThemeMode mode = ThemeMode.light,
  }) async {
    tester.view.physicalSize = Size(width, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final now = DateTime.now();
    final month = '${now.year}-${now.month.toString().padLeft(2, '0')}';
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          // The currencies are given outright, but the screen waits for the accounts to be known.
          accountsProvider.overrideWith(_NoAccounts.new),
          settingsProvider.overrideWith(_NoSettings.new),
          analyticsCurrenciesProvider.overrideWithValue(const ['PLN']),
          categoriesProvider.overrideWith(_Categories.new),
          spendByPeriodProvider.overrideWith(
            (ref, params) async => SettledFigures(SpendByPeriodResponse(
              periods: [PeriodSpend(period: month, amountMinor: Int64(12000))],
            )),
          ),
          spendByCategoryProvider.overrideWith(
            (ref, params) async => SettledFigures(SpendByCategoryResponse(
              items: [
                CategorySpend(categoryId: 'a', amountMinor: Int64(5000)),
                CategorySpend(categoryId: 'b', amountMinor: Int64(4000)),
                CategorySpend(categoryId: 'c', amountMinor: Int64(1000)),
              ],
            )),
          ),
        ],
        child: MaterialApp(
          themeMode: mode,
          theme: ThemeData(colorSchemeSeed: Colors.green),
          darkTheme: ThemeData(
            colorSchemeSeed: Colors.green,
            brightness: Brightness.dark,
          ),
          localizationsDelegates: [
            ...PrudentLocalizations.localizationsDelegates,
            ...GlobalMaterialLocalizations.delegates,
            zenWidgetsLocaleDelegate,
          ],
          supportedLocales: PrudentLocalizations.supportedLocales,
          home: const ZenPageWidthScope(
            maxWidth: prudentContentMaxWidth,
            child: AnalyticsScreen(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> openByCategory(WidgetTester tester) async {
    await tester.tap(find.text('Spend by category').last);
    await tester.pumpAndSettle();
  }

  final barChart = find.byWidgetPredicate(
    (w) => w is CustomPaint && w.painter is BarChartPainter,
  );

  double bodySize(WidgetTester tester) =>
      Theme.of(
        tester.element(find.byType(AnalyticsScreen)),
      ).textTheme.bodyMedium!.fontSize!;

  for (final (name, width, expected) in [
    ('wide', 1600.0, prudentChartMaxWidth),
    ('narrow', 400.0, 368.0),
  ]) {
    group('$name window ($width px)', () {
      testWidgets('the content column is bounded and fills a narrow window', (
        tester,
      ) async {
        await pump(tester, width);
        final toggle =
            tester
                .getSize(find.byType(ZenSegmentedControl<AnalyticsView>))
                .width;
        final chart = tester.getSize(barChart).width;
        expect(toggle, lessThanOrEqualTo(expected));
        expect(chart, lessThanOrEqualTo(expected));
        if (width < prudentChartMaxWidth) {
          expect(chart, greaterThan(width - 75));
          expect(toggle, greaterThan(width - 75));
        } else {
          expect(chart, greaterThan(prudentChartMaxWidth - 40));
        }
      });

      testWidgets(
        'legend rows are divided and keep name and figures within the column',
        (tester) async {
          await pump(tester, width);
          await openByCategory(tester);

          expect(find.byType(LegendRow), findsNWidgets(3));
          expect(
            find.descendant(
              of: find.byType(AnalyticsScreen),
              matching: find.byType(Divider),
            ),
            findsNWidgets(2),
          );
          for (final row in tester.widgetList<LegendRow>(
            find.byType(LegendRow),
          )) {
            expect(row.label, isNotEmpty);
          }
          final left = tester.getTopLeft(find.text('Food')).dx;
          final right = tester.getTopRight(find.text('50.00 PLN')).dx;
          expect(right - left, lessThanOrEqualTo(expected));
        },
      );

      testWidgets(
        'legend text is no smaller than the body, in light and dark',
        (tester) async {
          for (final mode in ThemeMode.values.where(
            (m) => m != ThemeMode.system,
          )) {
            await pump(tester, width, mode: mode);
            await openByCategory(tester);
            for (final text in ['Food', '50%', '50.00 PLN']) {
              final style = tester.widget<Text>(find.text(text)).style!;
              expect(
                style.fontSize,
                greaterThanOrEqualTo(bodySize(tester)),
                reason: text,
              );
              expect(
                style.color,
                Theme.of(tester.element(find.text(text))).colorScheme.onSurface,
              );
            }
          }
        },
      );

      testWidgets(
        'the bar chart labels are body-sized and the chart is bounded',
        (tester) async {
          await pump(tester, width);
          final painter =
              tester
                  .widgetList<CustomPaint>(find.byType(CustomPaint))
                  .map((p) => p.painter)
                  .whereType<BarChartPainter>()
                  .single;
          expect(
            painter.labelStyle.fontSize,
            greaterThanOrEqualTo(bodySize(tester)),
          );
          expect(tester.getSize(barChart).width, lessThanOrEqualTo(expected));
          expect(tester.takeException(), isNull);
        },
      );
    });
  }
}
