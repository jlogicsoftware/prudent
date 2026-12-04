import 'package:fixnum/fixnum.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zen_core/zen_core.dart';
import 'package:zen_ui_widgets/zen_ui_widgets.dart';

import 'package:prudent_proto/generated/prudent/v1/categories.pb.dart';
import '../l10n/generated/prudent_localizations.dart';
import '../log_failure.dart';
import '../money.dart';
import 'budget_actions.dart';
import 'budget_month.dart';
import 'budget_reset_error.dart';

/// Restarts a category's carry-over from the month the overview is showing (ADR-046): carry-over into
/// that month becomes zero and only budgeted months from it on count toward later ones.
///
/// It says what is at stake before asking — the carry-over the reset discards, which is the figure
/// on the card — and that nothing else changes: no budget and no record is touched, earlier months
/// keep their own figures, and the reset is kept in a history from which it can be taken back. The
/// optional note is the person's own words for why (at most 500 characters).
///
/// The form stays open when the reset is refused, with a localized sentence about it
/// ([budgetResetErrorText]).
class BudgetResetForm extends ConsumerStatefulWidget {
  const BudgetResetForm({
    super.key,
    required this.category,
    required this.month,
    required this.currency,
    required this.carryOverMinor,
  });

  final Category category;
  final BudgetMonth month;
  final String currency;

  /// The carry-over into [month] that is on screen: what the reset discards.
  final Int64 carryOverMinor;

  @override
  ConsumerState<BudgetResetForm> createState() => _BudgetResetFormState();
}

class _BudgetResetFormState extends ConsumerState<BudgetResetForm> {
  final _note = TextEditingController();
  ZenError? _failure;
  bool _saving = false;

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    setState(() {
      _saving = true;
      _failure = null;
    });
    try {
      await ref
          .read(budgetActionsProvider)
          .resetCarryOver(
            categoryId: widget.category.id,
            month: widget.month.wire,
            currency: widget.currency,
            note: _note.text.trim(),
          );
      if (mounted) Navigator.pop(context);
    } on ZenError catch (error) {
      logFailure('Resetting a carry-over failed.', error);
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
    final month = DateFormat.yMMMM(locale).format(widget.month.firstDay);

    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(t.budgetResetTitle(widget.category.title), style: theme.textTheme.titleLarge),
          const SizedBox(height: 8),
          Text(t.budgetResetExplain(month, widget.currency), style: theme.textTheme.bodyMedium),
          const SizedBox(height: 8),
          Text(
            t.budgetResetDiscards('${formatMinorUnits(widget.carryOverMinor)} ${widget.currency}'),
            style: theme.textTheme.titleSmall,
          ),
          const SizedBox(height: 16),
          ZenTextField(label: t.budgetNoteField, controller: _note, maxLength: 500),
          if (_failure != null) ...[
            const SizedBox(height: 8),
            Text(
              budgetResetErrorText(t, _failure!),
              style: TextStyle(color: theme.colorScheme.error),
            ),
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
              ZenButton(label: t.budgetResetConfirm, isLoading: _saving, onPressed: _submit),
            ],
          ),
        ],
      ),
    );
  }
}
