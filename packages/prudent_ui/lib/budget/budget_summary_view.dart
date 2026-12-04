import 'package:material_ui/material_ui.dart';
import 'package:intl/intl.dart';
import 'package:zen_ui_widgets/zen_ui_widgets.dart';

import 'package:prudent_proto/generated/prudent/v1/budgets.pb.dart';
import 'package:prudent_proto/generated/prudent/v1/categories.pb.dart';
import '../l10n/generated/prudent_localizations.dart';
import 'budget_card.dart';
import 'budget_card_menu.dart';
import 'budget_figures.dart';
import 'budget_month.dart';

/// One month's budgets in one currency: the totals, then a card per budgeted category.
///
/// A month with no budgeted category gets its own empty state rather than a card of zeros — an
/// empty summary says "nothing is budgeted", which is different from "everything budgeted is at
/// zero" (ADR-047), and spending in an unbudgeted category is in no figure to show (ADR-044).
class BudgetSummaryView extends StatelessWidget {
  const BudgetSummaryView({
    super.key,
    required this.summary,
    required this.month,
    required this.categories,
    required this.onAdd,
  });

  final BudgetSummaryResponse summary;
  final BudgetMonth month;
  final Map<String, Category> categories;

  /// Opens the form for a new budget in this month and currency.
  final VoidCallback onAdd;

  @override
  Widget build(BuildContext context) {
    final t = PrudentLocalizations.of(context);
    final locale = Localizations.localeOf(context).toLanguageTag();
    final monthLabel = DateFormat.yMMMM(locale).format(month.firstDay);

    if (summary.items.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.savings_outlined,
                size: 48,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
              const SizedBox(height: 12),
              Text(
                t.budgetEmpty(monthLabel, summary.currency),
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodyLarge,
              ),
              const SizedBox(height: 16),
              ZenButton(label: t.budgetAdd, icon: Icons.add, onPressed: onAdd),
            ],
          ),
        ),
      );
    }

    final items = budgetItemsByTitle(summary.items, categories, t.chartUnknownCategory);
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        BudgetCard(
          title: t.budgetTotal,
          figures: BudgetFigures.ofTotals(summary),
          currency: summary.currency,
        ),
        const SizedBox(height: 8),
        for (final item in items)
          BudgetCard(
            title: categories[item.categoryId]?.title ?? t.chartUnknownCategory,
            archived: categories[item.categoryId]?.archived ?? false,
            menu: BudgetCardMenu(
              // A category the list does not hold (not loaded, or deleted meanwhile) is still a
              // budget the person can remove, so the menu is built on a stand-in carrying its id.
              category:
                  categories[item.categoryId] ??
                  Category(id: item.categoryId, title: t.chartUnknownCategory),
              item: item,
              month: month,
              currency: summary.currency,
            ),
            figures: BudgetFigures.ofItem(item),
            currency: summary.currency,
            carryOverResetMonth:
                item.carryOverResetMonth.isEmpty
                    ? null
                    : _formatWireMonth(item.carryOverResetMonth, locale),
          ),
      ],
    );
  }

  /// `YYYY-MM` from the server to a readable month; the raw text if it is somehow not one, so a
  /// reset is never shown as a blank or a guess.
  static String _formatWireMonth(String wire, String locale) {
    final parts = wire.split('-');
    final year = parts.length == 2 ? int.tryParse(parts[0]) : null;
    final monthNumber = parts.length == 2 ? int.tryParse(parts[1]) : null;
    if (year == null || monthNumber == null) return wire;
    return DateFormat.yMMMM(locale).format(BudgetMonth(year, monthNumber).firstDay);
  }
}
