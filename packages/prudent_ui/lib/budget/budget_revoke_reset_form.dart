import 'package:fixnum/fixnum.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zen_core/zen_core.dart';
import 'package:zen_ui_widgets/zen_ui_widgets.dart';

import 'package:prudent_proto/generated/prudent/v1/budgets.pb.dart';
import 'package:prudent_proto/generated/prudent/v1/categories.pb.dart';
import '../l10n/generated/prudent_localizations.dart';
import '../load_error_view.dart';
import '../log_failure.dart';
import '../money.dart';
import '../providers.dart';
import 'budget_actions.dart';
import 'budget_revoke_error.dart';

/// Takes back the carry-over reset that bounds a category's figure (ADR-046): the carry-over it
/// discarded counts in full again, and the entry stays in the history, marked revoked.
///
/// The summary names only the month of the reset, so the entry itself — its id, what it discarded and
/// the note — is read from the reset history ([budgetResetsProvider]) and shown before the person
/// confirms. If no such entry is in effect any more (taken back on another device since the summary
/// was read), the form says so and offers nothing to confirm.
///
/// The form stays open when the revoke is refused, with a localized sentence about it
/// ([budgetRevokeErrorText]).
class BudgetRevokeResetForm extends ConsumerStatefulWidget {
  const BudgetRevokeResetForm({
    super.key,
    required this.category,
    required this.resetMonth,
    required this.currency,
  });

  final Category category;

  /// `YYYY-MM`: the summary's `carry_over_reset_month` for the category.
  final String resetMonth;
  final String currency;

  @override
  ConsumerState<BudgetRevokeResetForm> createState() => _BudgetRevokeResetFormState();
}

class _BudgetRevokeResetFormState extends ConsumerState<BudgetRevokeResetForm> {
  ZenError? _failure;
  bool _saving = false;

  Future<void> _submit(String id) async {
    setState(() {
      _saving = true;
      _failure = null;
    });
    try {
      await ref.read(budgetActionsProvider).revokeReset(id);
      if (mounted) Navigator.pop(context);
    } on ZenError catch (error) {
      logFailure('Taking a carry-over reset back failed.', error);
      if (!mounted) return;
      setState(() {
        _saving = false;
        _failure = error;
      });
    }
  }

  /// The reset in effect for the month, or null when there is none.
  BudgetCarryOverReset? _inEffect(List<BudgetCarryOverReset> resets) =>
      resets.where((r) => r.month == widget.resetMonth && r.revokedAtMs == Int64.ZERO).firstOrNull;

  @override
  Widget build(BuildContext context) {
    final t = PrudentLocalizations.of(context);
    final theme = Theme.of(context);
    final locale = Localizations.localeOf(context).toLanguageTag();
    final params = BudgetResetsParams(categoryId: widget.category.id, currency: widget.currency);
    final resets = ref.watch(budgetResetsProvider(params));
    final year = int.tryParse(widget.resetMonth.split('-').first);
    final monthNumber = int.tryParse(widget.resetMonth.split('-').last);
    final month =
        year == null || monthNumber == null
            ? widget.resetMonth
            : DateFormat.yMMMM(locale).format(DateTime(year, monthNumber));

    final reset = resets.value == null ? null : _inEffect(resets.value!);

    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(t.budgetRevokeTitle(widget.category.title), style: theme.textTheme.titleLarge),
          const SizedBox(height: 8),
          resets.when(
            loading: () => const Center(child: ZenProgressIndicator()),
            error:
                (error, stack) => LoadErrorView(
                  message: t.budgetResetsLoadError,
                  error: error,
                  stackTrace: stack,
                  onRetry: () => ref.invalidate(budgetResetsProvider(params)),
                  compact: true,
                ),
            data: (_) {
              if (reset == null) {
                return Text(t.budgetRevokeNone, style: theme.textTheme.bodyLarge);
              }
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(t.budgetRevokeExplain(month), style: theme.textTheme.bodyMedium),
                  const SizedBox(height: 8),
                  Text(
                    t.budgetRevokeDiscarded(
                      '${formatMinorUnits(reset.discardedMinor)} ${widget.currency}',
                    ),
                    style: theme.textTheme.titleSmall,
                  ),
                  if (reset.note.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(t.budgetRevokeNote(reset.note), style: theme.textTheme.bodyMedium),
                  ],
                ],
              );
            },
          ),
          if (_failure != null) ...[
            const SizedBox(height: 8),
            Text(
              budgetRevokeErrorText(t, _failure!),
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
              ZenButton(
                label: t.budgetRevokeConfirm,
                isLoading: _saving,
                onPressed: reset == null ? null : () => _submit(reset.id),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
