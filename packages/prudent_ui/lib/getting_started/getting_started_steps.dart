import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:prudent_proto/generated/prudent/v1/accounts.pb.dart';
import 'package:prudent_proto/generated/prudent/v1/budgets.pb.dart';
import 'package:prudent_proto/generated/prudent/v1/categories.pb.dart';
import 'package:zen_ui_widgets/zen_ui_widgets.dart';

import '../account/add_account_form.dart';
import '../budget/budget_form.dart';
import '../budget/budget_month.dart';
import '../category/add_category_form.dart';
import '../category/selectable_categories.dart';
import '../goal/goal_form.dart';
import '../imports/import_statement_screen.dart';
import '../l10n/generated/prudent_localizations.dart';
import '../load_error_view.dart';
import '../plan/plan_form.dart';
import '../providers.dart';
import 'getting_started_providers.dart';
import 'getting_started_step.dart';

/// The steps of the guide (jlogicsoftware/prudent#78, ADR-196), for the card on Overview and the
/// page Settings opens. Each opens the form or page the app already has for it; nothing is created
/// here, and only the account is needed before the rest.
///
/// **What is done is read from the ledger, never remembered**, so a step done elsewhere is ticked
/// and one undone is not. Importing has no tick: an import leaves ordinary records, and nothing
/// says how they came.
///
/// **A step that would only lead to a refusal waits**: a budget for a currency and an expense
/// category, a plan for an account and a category, and an import for the same two, because its rows
/// cannot be confirmed without a category. The budgets are read before one is offered, because the
/// form replaces a budget its slot already has.
class GettingStartedSteps extends ConsumerWidget {
  const GettingStartedSteps({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = PrudentLocalizations.of(context);
    final accountsRead = ref.watch(accountsProvider);
    final categoriesRead = ref.watch(categoriesProvider);
    final budgetsRead = ref.watch(budgetsProvider);
    final plansRead = ref.watch(plansProvider);
    final goalsRead = ref.watch(goalsProvider);

    final hasAccount = (accountsRead.value ?? const <Account>[]).isNotEmpty;
    final categories = selectableCategories(categoriesRead.value ?? const <Category>[]);
    final expense = selectableCategories(categories, expense: true);
    final currency = ref.watch(analyticsCurrenciesProvider).firstOrNull;
    final budgets = budgetsRead.value;
    final hasBudget = budgets?.isNotEmpty ?? false;
    final hasPlan = plansRead.value?.isNotEmpty ?? false;
    final hasGoal = goalsRead.value?.isNotEmpty ?? false;
    final allDone = hasAccount && categories.isNotEmpty && hasBudget && hasPlan && hasGoal;
    final failed =
        [accountsRead, categoriesRead, budgetsRead, plansRead, goalsRead]
            // Also while it loads: a failed read is retried on its own, for longer than anyone waits, and
            // meanwhile a step already done would look undone with nothing said.
            .where((read) => read.hasError)
            .firstOrNull;

    void openForm(Widget form) =>
        showAdaptivePresentation<void>(context, builder: (_) => form);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Text(
            allDone
                ? t.gettingStartedAllDone
                : hasAccount
                ? t.gettingStartedOptional
                : t.gettingStartedIntro,
          ),
        ),
        if (failed != null)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: LoadErrorView(
              message: t.gettingStartedCheckFailed,
              error: failed.error!,
              stackTrace: failed.stackTrace,
              compact: true,
              onRetry: () {
                if (accountsRead.hasError) ref.invalidate(accountsProvider);
                if (categoriesRead.hasError) ref.invalidate(categoriesProvider);
                if (budgetsRead.hasError) ref.invalidate(budgetsProvider);
                if (plansRead.hasError) ref.invalidate(plansProvider);
                if (goalsRead.hasError) ref.invalidate(goalsProvider);
              },
            ),
          ),
        ?ref.watch(gettingStartedLeadProvider)?.call(context),
        GettingStartedStep(
          icon: Icons.account_balance_wallet_outlined,
          title: t.addAccountTooltip,
          hint: t.gettingStartedAccountHint,
          done: hasAccount,
          // The form's own `ref`, here and for the category: a sync can take this widget off the
          // screen while the form is open, and its `ref` with it.
          onTap: () => openForm(Consumer(builder: (_, ref, _) => addAccountForm(ref))),
        ),
        GettingStartedStep(
          icon: Icons.category_outlined,
          title: t.addCategoryTooltip,
          hint: t.gettingStartedCategoryHint,
          done: categories.isNotEmpty,
          onTap: () => openForm(Consumer(builder: (_, ref, _) => addCategoryForm(ref))),
        ),
        GettingStartedStep(
          icon: Icons.upload_file,
          title: t.importStatementTooltip,
          hint: t.gettingStartedImportHint,
          onTap:
              hasAccount && categories.isNotEmpty
                  ? () => showZenDetail<void>(
                    context,
                    builder: (_) => const ImportStatementScreen(),
                  )
                  : null,
        ),
        GettingStartedStep(
          icon: Icons.savings_outlined,
          title: t.budgetAdd,
          hint: t.gettingStartedBudgetHint,
          done: hasBudget,
          onTap:
              currency != null && expense.isNotEmpty && budgets != null
                  ? () => openForm(_budgetForm(currency, budgets))
                  : null,
        ),
        GettingStartedStep(
          icon: Icons.event_repeat,
          title: t.planNew,
          hint: t.gettingStartedPlanHint,
          done: hasPlan,
          onTap: hasAccount && categories.isNotEmpty ? () => openForm(const PlanForm()) : null,
        ),
        GettingStartedStep(
          icon: Icons.flag_outlined,
          title: t.goalNew,
          hint: t.gettingStartedGoalHint,
          done: hasGoal,
          onTap: hasAccount ? () => openForm(const GoalForm()) : null,
        ),
      ],
    );
  }

  /// A budget for this month in the first currency, the one the Budgets tab opens on.
  static BudgetForm _budgetForm(String currency, List<Budget> budgets) {
    final month = BudgetMonth.of(DateTime.now());
    return BudgetForm(
      month: month,
      currency: currency,
      budgeted: {
        for (final budget in budgets)
          if (budget.month == month.wire && budget.currency == currency) budget.categoryId,
      },
    );
  }
}
