import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:zen_ui_widgets/zen_ui_widgets.dart';

import '../account/account_balances_subtitle.dart';
import '../account/account_screen.dart';
import '../account/unsettled_balance_note.dart';
import '../empty_state_view.dart';
import '../account/add_account_form.dart';
import '../getting_started/getting_started_card.dart';
import '../getting_started/getting_started_providers.dart';
import '../getting_started/getting_started_stage.dart';
import '../l10n/generated/prudent_localizations.dart';
import '../load_error_view.dart';
import '../money.dart';
import '../reminder/reminder_bell.dart';
import '../record/add_record.dart';
import 'overview_totals.dart';
import 'planned_cash_flow_section.dart';
import '../providers.dart';

/// Real totals, replacing the two placeholder `Text` widgets this screen shipped with
/// (docs/prudent-migration-plan.md, Phase 4 — new product work, not a port).
///
/// Honours the three account flags nothing could previously set: `isActive` gates both sections
/// below (an inactive account is kept for its history, not shown here); `includeInOverview`
/// controls the account list; `includeInTotal` controls which accounts feed the totals. The two
/// are independent, so a savings account can be visible without counting toward spendable funds.
///
/// PER-CURRENCY, NEVER BLENDED (docs/DECISIONS.md ADR-009): Prudent does no FX, so there is no
/// single "total balance" number. Each currency gets its own row, main currency first.
///
/// PLANNED CASH FLOW (jlogicsoftware/prudent#58) is a section of its own beneath the balances and
/// is never added to them: it is money still expected, not money that moved, so no figure above it
/// changes when it is shown or hidden. Settings controls its visibility.
///
/// GETTING STARTED (jlogicsoftware/prudent#78, ADR-196) stands in for the empty page while there is
/// no account, and stays above the balances after the first one is added here, until it is hidden.
class OverviewScreen extends ConsumerWidget {
  const OverviewScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = PrudentLocalizations.of(context);
    final accountsAsync = ref.watch(accountsProvider);
    final mainCurrency = ref.watch(settingsProvider).value?.mainCurrency;
    final showPlanned = ref.watch(plannedCashFlowVisibleProvider);

    // Accounts and the reminder centre open as this screen's detail (ADR-062): beside it on a wide
    // host, so the navigation sidebar stays, and a full-screen push on a narrow one.
    return ZenDetailHost(
      // The Builder's context sits under the host, which is where showZenDetail looks for it.
      child: Builder(
        builder:
            (context) => ZenPageScaffold(
              title: t.appTitle,
              actions: [
                if (accountsAsync.value?.isNotEmpty == true)
                  ZenIconButton(
                    icon: Icons.add,
                    label: t.addRecordTooltip,
                    onPressed: () => showAddRecord(context, ref),
                  ),
                const ReminderBell(),
                ZenIconButton(
                  icon: Icons.list,
                  label: t.accountsTitle,
                  onPressed:
                      () => showZenDetail<void>(
                        context,
                        builder: (_) => const AccountScreen(),
                      ),
                ),
              ],
              body: accountsAsync.when(
                loading: () => const Center(child: ZenProgressIndicator()),
                error:
                    (error, stack) => LoadErrorView(
                      message: t.accountsLoadError,
                      error: error,
                      stackTrace: stack,
                      onRetry: () => ref.invalidate(accountsProvider),
                    ),
                data: (accounts) {
                  final overviewAccounts = accountsForOverview(accounts);
                  final disputed = ref.watch(disputedInTotalProvider);
                  final totals = totalsByCurrency(accounts, mainCurrency, disputed: disputed);
                  final leftOutOfTotals = unsettledInTotals(
                    accounts,
                    ref.watch(unsettledBalancesProvider),
                    disputed: disputed,
                  );

                  final stage = ref.watch(gettingStartedProvider);
                  final showGuide =
                      stage == GettingStartedStage.active ||
                      (accounts.isEmpty && stage == GettingStartedStage.unseen);

                  if (overviewAccounts.isEmpty &&
                      totals.isEmpty &&
                      disputed.isEmpty &&
                      !showGuide) {
                    return EmptyStateView(
                      message: t.overviewEmpty,
                      actionLabel: t.addAccountTooltip,
                      onAction:
                          () => showAdaptivePresentation<void>(
                            context,
                            builder: (_) => addAccountForm(ref),
                          ),
                    );
                  }

                  return ListView(
                    padding: const EdgeInsets.all(16),
                    children: [
                      if (showGuide) ...[
                        const GettingStartedCard(),
                        const SizedBox(height: 24),
                      ],
                      if (totals.isNotEmpty || disputed.isNotEmpty) ...[
                        Text(
                          t.overviewTotalsTitle,
                          style: Theme.of(context).textTheme.headlineSmall,
                        ),
                        UnsettledBalanceNote(count: leftOutOfTotals),
                        const SizedBox(height: 8),
                        for (final entry in totals.entries)
                          Card(
                            child: ZenListRow(
                              title: entry.key,
                              trailing: Text(
                                '${formatMinorUnits(entry.value)} ${entry.key}',
                                style: Theme.of(context).textTheme.titleLarge,
                              ),
                            ),
                          ),
                        const SizedBox(height: 24),
                      ],
                      if (overviewAccounts.isNotEmpty) ...[
                        Text(
                          t.overviewAccountsTitle,
                          style: Theme.of(context).textTheme.headlineSmall,
                        ),
                        const SizedBox(height: 8),
                        for (final account in overviewAccounts)
                          Card(
                            child: ZenListRow(
                              title: account.name,
                              subtitleContent: AccountBalancesSubtitle(account: account),
                            ),
                          ),
                        const SizedBox(height: 24),
                      ],
                      if (showPlanned && accounts.isNotEmpty)
                        PlannedCashFlowSection(
                          accounts: accounts,
                          mainCurrency: mainCurrency,
                        ),
                    ],
                  );
                },
              ),
            ),
      ),
    );
  }
}
