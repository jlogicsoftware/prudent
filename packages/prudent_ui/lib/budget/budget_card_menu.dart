import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zen_core/zen_core.dart';
import 'package:zen_ui_widgets/zen_ui_widgets.dart';

import 'package:prudent_proto/generated/prudent/v1/budgets.pb.dart';
import 'package:prudent_proto/generated/prudent/v1/categories.pb.dart';
import '../l10n/generated/prudent_localizations.dart';
import '../log_failure.dart';
import 'budget_actions.dart';
import 'budget_form.dart';
import 'budget_month.dart';
import 'budget_refusal_dialog.dart';
import 'budget_remove_error.dart';
import 'budget_reset_form.dart';
import 'budget_revoke_reset_form.dart';
import '../pop_own_route.dart';

enum _BudgetAction { edit, remove, reset, revoke }

/// What a person can do to one category's budget from its card: change the amount, remove the
/// budget, reset the carry-over into the month shown, and take back the reset that bounds it.
///
/// A reset is offered only where it can be made: a category whose carry-over is already reset from
/// this very month has a reset in effect for the slot, and a second is refused (ADR-046), so there
/// the card offers taking it back instead. A reset of an earlier month is no obstacle — the new
/// one bounds the carry-over from this month and discards what the earlier one left counted.
///
/// An archived category keeps all of it: the amount it already has can be corrected and removed
/// (ADR-047). Only a new budget is refused, and that is [BudgetForm]'s to offer or not.
class BudgetCardMenu extends ConsumerWidget {
  const BudgetCardMenu({
    super.key,
    required this.category,
    required this.item,
    required this.month,
    required this.currency,
  });

  final Category category;
  final CategoryBudgetSummary item;
  final BudgetMonth month;
  final String currency;

  Future<void> _onSelected(BuildContext context, WidgetRef ref, _BudgetAction action) async {
    switch (action) {
      case _BudgetAction.edit:
        await showAdaptivePresentation<void>(
          context,
          builder:
              (_) => BudgetForm(
                month: month,
                currency: currency,
                category: category,
                amountMinor: item.planMinor,
              ),
        );
      case _BudgetAction.remove:
        await _remove(context, ref);
      case _BudgetAction.reset:
        await showAdaptivePresentation<void>(
          context,
          builder:
              (_) => BudgetResetForm(
                category: category,
                month: month,
                currency: currency,
                carryOverMinor: item.carryOverMinor,
              ),
        );
      case _BudgetAction.revoke:
        await showAdaptivePresentation<void>(
          context,
          builder:
              (_) => BudgetRevokeResetForm(
                category: category,
                resetMonth: item.carryOverResetMonth,
                currency: currency,
              ),
        );
    }
  }

  Future<void> _remove(BuildContext context, WidgetRef ref) async {
    final t = PrudentLocalizations.of(context);
    final locale = Localizations.localeOf(context).toLanguageTag();
    final confirmed = await showDialog<bool>(
      context: context,
      builder:
          (ctx) => AlertDialog(
            title: Text(t.budgetRemoveTitle),
            content: Text(
              t.budgetRemoveConfirm(
                category.title,
                DateFormat.yMMMM(locale).format(month.firstDay),
                currency,
              ),
            ),
            actions: [
              ZenButton(
                label: t.cancel,
                variant: ZenButtonVariant.text,
                onPressed: () => Navigator.pop(ctx, false),
              ),
              ZenButton(
                label: t.budgetRemoveAction,
                variant: ZenButtonVariant.text,
                onPressed: () => Navigator.pop(ctx, true),
              ),
            ],
          ),
    );
    if (confirmed != true) return;
    try {
      await ref
          .read(budgetActionsProvider)
          .remove(categoryId: category.id, month: month.wire, currency: currency);
    } on ZenError catch (error) {
      logFailure('Removing a budget failed.', error);
      if (!context.mounted || !routeIsOpen(context)) return;
      await showBudgetRefusal(
        context,
        title: category.title,
        text: budgetRemoveErrorText(t, error),
      );
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = PrudentLocalizations.of(context);
    final resetHere = item.carryOverResetMonth == month.wire;
    final resetInEffect = item.carryOverResetMonth.isNotEmpty;
    return PopupMenuButton<_BudgetAction>(
      tooltip: t.budgetActions,
      onSelected: (action) => _onSelected(context, ref, action),
      itemBuilder:
          (_) => [
            PopupMenuItem(value: _BudgetAction.edit, child: Text(t.budgetActionEdit)),
            PopupMenuItem(value: _BudgetAction.remove, child: Text(t.budgetActionRemove)),
            if (!resetHere)
              PopupMenuItem(value: _BudgetAction.reset, child: Text(t.budgetActionReset)),
            if (resetInEffect)
              PopupMenuItem(value: _BudgetAction.revoke, child: Text(t.budgetActionRevoke)),
          ],
    );
  }
}
