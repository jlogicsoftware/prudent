import 'package:fixnum/fixnum.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zen_core/zen_core.dart';
import 'package:zen_ui_widgets/zen_ui_widgets.dart';

import 'package:prudent_proto/generated/prudent/v1/categories.pb.dart';
import '../category/selectable_categories.dart';
import '../l10n/generated/prudent_localizations.dart';
import '../log_failure.dart';
import '../money.dart';
import '../providers.dart';
import 'budget_actions.dart';
import 'budget_month.dart';
import 'budget_save_error.dart';

/// Sets a category's budget for one month in one currency (ADR-043): a new one, or — when
/// [category] is given — a new amount for the one it has.
///
/// The slot is the month and currency the overview is showing, so there is nothing to choose
/// about them here and nothing to get wrong. A new budget is offered the active expense categories
/// that have none in the slot ([budgeted] names the ones that have): setting a budget replaces the
/// one a slot holds, and a form that offered it would overwrite an amount the person never saw. An
/// archived category takes no new budget (ADR-047), so it is not offered either; a budget it
/// already has can still be corrected.
///
/// The form stays open when the budget is refused, with a localized sentence about it
/// ([budgetSaveErrorText]): closing it would throw away what was typed for a reason the person
/// never saw.
class BudgetForm extends ConsumerStatefulWidget {
  const BudgetForm({
    super.key,
    required this.month,
    required this.currency,
    this.category,
    this.amountMinor,
    this.budgeted = const {},
  });

  final BudgetMonth month;
  final String currency;

  /// The category whose amount is being changed, or null for a new budget.
  final Category? category;

  /// That category's current amount, shown in the field.
  final Int64? amountMinor;

  /// The ids of the categories that already have a budget in this month and currency.
  final Set<String> budgeted;

  @override
  ConsumerState<BudgetForm> createState() => _BudgetFormState();
}

class _BudgetFormState extends ConsumerState<BudgetForm> {
  late final TextEditingController _amount;
  Category? _category;
  String? _amountError;
  ZenError? _failure;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    final amount = widget.amountMinor;
    _amount = TextEditingController(text: amount == null ? '' : formatMinorUnits(amount));
  }

  @override
  void dispose() {
    _amount.dispose();
    super.dispose();
  }

  Future<void> _submit(PrudentLocalizations t, Category category) async {
    final canonical = normalizeAmount(
      _amount.text,
      maxFractionDigits: minorUnitDigits,
      allowNegative: false,
    );
    final minor = canonical == null ? null : parseMinorUnits(canonical);
    final valid = minor != null && minor > Int64.ZERO;
    setState(() => _amountError = valid ? null : t.budgetAmountInvalid);
    if (!valid) return;

    setState(() {
      _saving = true;
      _failure = null;
    });
    try {
      await ref
          .read(budgetActionsProvider)
          .set(
            categoryId: category.id,
            month: widget.month.wire,
            currency: widget.currency,
            amountMinor: minor,
          );
      if (mounted) Navigator.pop(context);
    } on ZenError catch (error) {
      logFailure('Setting a budget failed.', error);
      if (!mounted) return;
      setState(() {
        _saving = false;
        _failure = error;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = PrudentLocalizations.of(context);
    final theme = Theme.of(context);
    final locale = Localizations.localeOf(context).toLanguageTag();
    final editing = widget.category != null;

    final offered =
        editing
            ? const <Category>[]
            : [
              for (final category in selectableCategories(
                ref.watch(categoriesProvider).value ?? const <Category>[],
                expense: true,
              ))
                if (!widget.budgeted.contains(category.id)) category,
            ];
    final category = widget.category ?? (offered.contains(_category) ? _category : null);
    final nothingToOffer = !editing && offered.isEmpty;

    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(editing ? t.budgetEditTitle : t.budgetAddTitle, style: theme.textTheme.titleLarge),
          const SizedBox(height: 4),
          Text(
            t.budgetSlot(DateFormat.yMMMM(locale).format(widget.month.firstDay), widget.currency),
            style: theme.textTheme.bodyMedium,
          ),
          const SizedBox(height: 16),
          if (nothingToOffer)
            Text(t.budgetNoCategories, style: theme.textTheme.bodyLarge)
          else ...[
            if (editing)
              Text(widget.category!.title, style: theme.textTheme.titleMedium)
            else
              ZenSelect<Category>(
                label: t.budgetCategoryField,
                items: offered,
                itemLabel: (c) => c.title,
                value: category,
                onChanged: (value) => setState(() => _category = value),
              ),
            const SizedBox(height: 16),
            ZenAmountField(
              label: '${t.budgetAmountField} (${widget.currency})',
              controller: _amount,
              maxFractionDigits: minorUnitDigits,
              allowNegative: false,
              errorText: _amountError,
            ),
            if (_failure != null) ...[
              const SizedBox(height: 16),
              Text(
                budgetSaveErrorText(t, _failure!),
                style: TextStyle(color: theme.colorScheme.error),
              ),
            ],
          ],
          const SizedBox(height: 24),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              ZenButton(
                label: t.cancel,
                variant: ZenButtonVariant.text,
                onPressed: () => Navigator.pop(context),
              ),
              const SizedBox(width: 8),
              ZenButton(
                label: t.budgetSave,
                isLoading: _saving,
                onPressed: category == null ? null : () => _submit(t, category),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
