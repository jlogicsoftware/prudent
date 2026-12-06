import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:zen_ui_widgets/zen_ui_widgets.dart';

import 'package:prudent_proto/generated/prudent/v1/budgets.pb.dart';
import 'package:prudent_proto/generated/prudent/v1/categories.pb.dart';
import '../accounts_not_ready.dart';
import '../l10n/generated/prudent_localizations.dart';
import '../account/unsettled_balance_note.dart';
import '../load_error_view.dart';
import '../providers.dart';
import 'budget_form.dart';
import 'budget_month.dart';
import 'budget_month_bar.dart';
import 'budget_summary_view.dart';

/// The monthly budget overview (M3, jlogicsoftware/prudent#63): move between months and see, per
/// budgeted category and in total, the plan, what was carried in, what was spent, what remains and
/// the percentage used — with overspent and empty months stated distinctly.
///
/// ONE MONTH IN ONE CURRENCY AT A TIME (ADR-009, ADR-044): the currency is picked, never summed
/// across. The month and currency are view state, not settings — they change what this screen
/// asks for, not what any figure means — so they live here and start at the current month and the
/// main (first) currency every time the tab is opened.
class BudgetOverviewScreen extends ConsumerStatefulWidget {
  const BudgetOverviewScreen({super.key});

  @override
  ConsumerState<BudgetOverviewScreen> createState() => _BudgetOverviewScreenState();
}

class _BudgetOverviewScreenState extends ConsumerState<BudgetOverviewScreen> {
  BudgetMonth _month = BudgetMonth.of(DateTime.now());
  String? _currency;

  @override
  Widget build(BuildContext context) {
    final t = PrudentLocalizations.of(context);
    final notReady = accountsNotReady(context, ref, title: t.budgetsTitle);
    if (notReady != null) return notReady;
    final currencies = ref.watch(analyticsCurrenciesProvider);

    if (currencies.isEmpty) {
      return ZenPageScaffold(
        title: t.budgetsTitle,
        body: Center(child: Text(t.budgetNoAccounts)),
      );
    }
    final currency = currencies.contains(_currency) ? _currency! : currencies.first;

    final params = BudgetSummaryParams(month: _month.wire, currency: currency);
    final summaryAsync = ref.watch(budgetSummaryProvider(params));
    final categories = {
      for (final category in ref.watch(categoriesProvider).value ?? const <Category>[])
        category.id: category,
    };

    // Offered once the month's budgets are known: a category that already has one is not offered
    // again, because setting a budget would replace its amount unseen.
    final loaded = summaryAsync.value;
    final budgeted = <String>{
      for (final item in loaded?.value.items ?? const <CategoryBudgetSummary>[]) item.categoryId,
    };
    final VoidCallback? openAdd =
        loaded == null
            ? null
            : () => showAdaptivePresentation<void>(
              context,
              builder: (_) => BudgetForm(month: _month, currency: currency, budgeted: budgeted),
            );

    return ZenPageScaffold(
      title: t.budgetsTitle,
      actions: [ZenIconButton(icon: Icons.add, label: t.budgetAdd, onPressed: openAdd)],
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
            child: BudgetMonthBar(
              month: _month,
              isCurrent: _month == BudgetMonth.of(DateTime.now()),
              onPrevious: () => setState(() => _month = _month.previous),
              onNext: () => setState(() => _month = _month.next),
              onCurrent:
                  () => setState(() => _month = BudgetMonth.of(DateTime.now())),
            ),
          ),
          if (currencies.length > 1)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              child: ZenSelect<String>(
                label: t.budgetCurrency,
                items: currencies,
                itemLabel: (c) => c,
                value: currency,
                onChanged: (value) => setState(() => _currency = value),
              ),
            ),
          Expanded(
            child: summaryAsync.when(
              loading: () => const Center(child: ZenProgressIndicator()),
              error: (error, stack) => LoadErrorView(
                message: t.budgetLoadError,
                error: error,
                stackTrace: stack,
                onRetry: () => ref.invalidate(budgetSummaryProvider(params)),
              ),
              data:
                  (answer) => Column(
                    children: [
                      // What the figures leave out while devices disagree (ADR-116), said above them.
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        child: UnsettledBalanceNote(count: answer.leftOut),
                      ),
                      Expanded(
                        child: BudgetSummaryView(
                          summary: answer.value,
                          month: _month,
                          categories: categories,
                          onAdd: openAdd!,
                        ),
                      ),
                    ],
                  ),
            ),
          ),
        ],
      ),
    );
  }
}
