import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:zen_ui_widgets/zen_ui_widgets.dart';

import 'package:prudent_proto/generated/prudent/v1/accounts.pb.dart';
import '../account/unsettled_balance_note.dart';
import '../heading.dart';
import '../l10n/generated/prudent_localizations.dart';
import '../load_error_view.dart';
import '../providers.dart';
import '../plan/plans_screen.dart';
import '../plan/unsettled_plans_note.dart';
import 'planned_cash_flow.dart';
import 'planned_cash_flow_row.dart';

/// The planned section: per currency, expected income and spending kept apart, then their net.
/// A failed load is reported inside the section — the balances above it are unaffected and stay
/// readable.
class PlannedCashFlowSection extends ConsumerWidget {
  const PlannedCashFlowSection({super.key, required this.accounts, required this.mainCurrency});

  final List<Account> accounts;
  final String? mainCurrency;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = PrudentLocalizations.of(context);
    final theme = Theme.of(context);
    final planned = ref.watch(plannedOccurrencesProvider);

    return Padding(
      padding: const EdgeInsets.only(top: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Heading(t.plannedCashFlowTitle, style: theme.textTheme.headlineSmall),
          // Where a planned transaction is added, edited or deleted (jlogicsoftware/prudent#326).
          ZenButton(
            label: t.plansTitle,
            icon: Icons.event_repeat,
            variant: ZenButtonVariant.text,
            onPressed:
                () => showZenDetail<void>(context, builder: (_) => const PlansScreen()),
          ),
          const SizedBox(height: 8),
          planned.when(
            loading: () => const Center(child: ZenProgressIndicator()),
            error: (error, stack) => LoadErrorView(
              message: t.plannedCashFlowLoadError,
              error: error,
              stackTrace: stack,
              onRetry: () => ref.invalidate(plannedOccurrencesProvider),
              compact: true,
            ),
            data: (answer) {
              final disputed = ref.watch(disputedInTotalProvider);
              final flows = plannedCashFlowByCurrency(
                answer.value,
                accounts,
                mainCurrency,
                disputed: disputed,
              );
              // What the figures leave out is said above them, empty or not (ADR-163).
              final notes = [
                UnsettledPlansNote(count: answer.leftOut),
                UnsettledBalanceNote(count: disputedInPlanned(answer.value, disputed)),
              ];
              if (flows.isEmpty) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [...notes, Text(t.plannedCashFlowEmpty(plannedCashFlowDays))],
                );
              }
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  ...notes,
                  for (final entry in flows.entries)
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(entry.key, style: theme.textTheme.titleMedium),
                            const SizedBox(height: 8),
                            PlannedCashFlowRow(
                              t.plannedCashFlowIncome,
                              entry.value.income,
                              entry.key,
                            ),
                            PlannedCashFlowRow(
                              t.plannedCashFlowSpending,
                              entry.value.spending,
                              entry.key,
                            ),
                            const Divider(),
                            PlannedCashFlowRow(
                              t.plannedCashFlowNet,
                              entry.value.net,
                              entry.key,
                              emphasis: true,
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              );
            },
          ),
        ],
      ),
    );
  }
}
