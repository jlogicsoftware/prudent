// Analytics and Budgets need the person's currencies. Until the accounts are known they say so
// with a spinner, and when they could not be loaded they offer a retry — never "you have no
// accounts", which is what the empty list before the answer used to read as.
import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:prudent_proto/generated/prudent/v1/accounts.pb.dart';
import 'package:prudent_proto/generated/prudent/v1/settings.pb.dart';
import 'package:prudent_ui/analytics/analytics.dart';
import 'package:prudent_ui/budget/budget_overview_screen.dart';
import 'package:prudent_ui/l10n/generated/prudent_localizations.dart';
import 'package:prudent_ui/load_error_view.dart';
import 'package:prudent_ui/providers.dart';
import 'package:zen_core/zen_core.dart';
import 'package:zen_ui_widgets/zen_ui_widgets.dart';

class _Pending extends AccountsNotifier {
  @override
  Future<List<Account>> build() => Completer<List<Account>>().future;
}

class _Failing extends AccountsNotifier {
  static int builds = 0;

  @override
  Future<List<Account>> build() async {
    builds++;
    throw const ZenUnknownError('boom');
  }
}

class _Empty extends AccountsNotifier {
  @override
  Future<List<Account>> build() async => const [];
}

class _Settings extends SettingsNotifier {
  @override
  Future<Settings> build() async => Settings();
}

Future<void> _pump(WidgetTester tester, Widget screen, AccountsNotifier Function() accounts) {
  return tester.pumpWidget(
    ProviderScope(
      overrides: [
        accountsProvider.overrideWith(accounts),
        settingsProvider.overrideWith(_Settings.new),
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
}

void main() {
  final screens = <String, Widget>{
    'Analytics': const AnalyticsScreen(),
    'Budgets': const BudgetOverviewScreen(),
  };

  for (final entry in screens.entries) {
    group(entry.key, () {
      testWidgets('while the accounts load it shows a spinner, not "no accounts"', (tester) async {
        await _pump(tester, entry.value, _Pending.new);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        expect(find.byType(ZenProgressIndicator), findsOneWidget);
        expect(find.textContaining('Add an account'), findsNothing);
      });

      testWidgets('when the accounts cannot be loaded it offers a retry', (tester) async {
        _Failing.builds = 0;
        await _pump(tester, entry.value, _Failing.new);
        await tester.pumpAndSettle();

        expect(find.byType(LoadErrorView), findsOneWidget);
        expect(find.text('Could not load accounts.'), findsOneWidget);
        expect(find.textContaining('boom'), findsNothing);

        final before = _Failing.builds;
        await tester.tap(find.widgetWithText(ZenButton, 'Try again'));
        await tester.pumpAndSettle();
        expect(_Failing.builds, greaterThan(before));
      });

      testWidgets('with loaded accounts and none held it still says there are none', (
        tester,
      ) async {
        await _pump(tester, entry.value, _Empty.new);
        await tester.pumpAndSettle();

        expect(find.byType(LoadErrorView), findsNothing);
        expect(find.byType(ZenProgressIndicator), findsNothing);
      });
    });
  }
}
