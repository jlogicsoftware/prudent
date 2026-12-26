import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:zen_core/zen_core.dart';
import 'package:zen_ui_widgets/zen_ui_widgets.dart';

import 'package:prudent_proto/generated/prudent/v1/plans.pb.dart';
import '../heading.dart';
import '../l10n/generated/prudent_localizations.dart';
import '../load_error_view.dart';
import '../log_failure.dart';
import '../providers.dart';
import '../reminder/occurrence_detail_screen.dart';
import '../reminder/occurrence_figure_row.dart';
import 'plan_delete_error.dart';
import 'plan_figures.dart';
import 'plan_form.dart';
import 'plan_occurrence_tile.dart';
import 'unsettled_plan_note.dart';
import '../pop_own_route.dart';

/// How many of a plan's occurrences its detail lists. A daily plan has 366 within the window the
/// list reads, and a page of them is for scanning, not for scrolling; the rest are counted.
const planOccurrencesShown = 30;

/// One planned transaction: what it is, its schedule and reminder, and its overdue and upcoming
/// occurrences, each of which opens to be confirmed, skipped or restored (M2, ADR-039; M5). From
/// here it is edited or deleted.
///
/// The plan drawn is the one in [plansProvider] with [planId], so an edit shows at once; it is read
/// again by [PlanActions] after every change.
class PlanDetailScreen extends ConsumerStatefulWidget {
  const PlanDetailScreen({super.key, required this.planId});

  final String planId;

  @override
  ConsumerState<PlanDetailScreen> createState() => _PlanDetailScreenState();
}

class _PlanDetailScreenState extends ConsumerState<PlanDetailScreen> {
  bool _deleting = false;

  Future<void> _delete(Plan plan) async {
    final t = PrudentLocalizations.of(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder:
          (ctx) => AlertDialog(
            title: Text(t.planDeleteTitle),
            content: Text(t.planDeleteBody),
            actions: [
              ZenButton(
                label: t.cancel,
                variant: ZenButtonVariant.text,
                onPressed: () => Navigator.pop(ctx, false),
              ),
              ZenButton(
                label: t.planDeleteConfirm,
                variant: ZenButtonVariant.text,
                onPressed: () => Navigator.pop(ctx, true),
              ),
            ],
          ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _deleting = true);
    try {
      await ref.read(planActionsProvider).delete(plan.id);
      if (mounted) popOwnRoute(context, true);
    } on ZenError catch (error) {
      logFailure('Deleting a planned transaction failed.', error);
      if (!mounted) return;
      // A refusal can mean the plans on screen are out of date.
      ref.invalidate(plansProvider);
      setState(() => _deleting = false);
      if (!routeIsOpen(context)) return;
      await showDialog<void>(
        context: context,
        builder:
            (ctx) => AlertDialog(
              title: Text(plan.title),
              content: Text(planDeleteErrorText(t, error)),
              actions: [
                ZenButton(
                  label: t.okay,
                  variant: ZenButtonVariant.text,
                  onPressed: () => Navigator.pop(ctx),
                ),
              ],
            ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = PrudentLocalizations.of(context);
    final plansAsync = ref.watch(plansProvider);
    final plan = plansAsync.value?.where((p) => p.id == widget.planId).firstOrNull;

    return ZenPageScaffold(
      title: t.planDetailTitle,
      actions: [
        if (plan != null) ...[
          ZenIconButton(
            icon: Icons.edit_outlined,
            label: t.planEdit,
            onPressed:
                _deleting
                    ? null
                    : () => showAdaptivePresentation<void>(
                      context,
                      builder: (_) => PlanForm(plan: plan),
                    ),
          ),
          ZenIconButton(
            icon: Icons.delete_outline,
            label: t.planDelete,
            onPressed: _deleting ? null : () => _delete(plan),
          ),
        ],
      ],
      body: plansAsync.when(
        loading: () => const Center(child: ZenProgressIndicator()),
        error: (error, stack) => LoadErrorView(
          message: t.plansLoadError,
          error: error,
          stackTrace: stack,
          onRetry: () => ref.invalidate(plansProvider),
        ),
        data: (_) {
          if (plan == null) {
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Text(t.planGone, textAlign: TextAlign.center),
              ),
            );
          }
          return _body(context, t, plan);
        },
      ),
    );
  }

  Widget _body(BuildContext context, PrudentLocalizations t, Plan plan) {
    final theme = Theme.of(context);
    final locale = Localizations.localeOf(context).toString();
    final accounts = ref.watch(accountsProvider).value ?? const [];
    final categories = ref.watch(categoriesProvider).value ?? const [];
    final account = accounts.where((a) => a.id == plan.accountId).firstOrNull;
    final category = categories.where((c) => c.id == plan.categoryId).firstOrNull;
    final occurrencesAsync = ref.watch(planOccurrencesProvider(plan.id));

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Heading(plan.title, style: theme.textTheme.headlineSmall),
        const SizedBox(height: 16),
        OccurrenceFigureRow(t.occurrenceAmount, planAmountText(plan)),
        OccurrenceFigureRow(t.occurrenceAccount, account?.name ?? t.occurrenceUnknownAccount),
        OccurrenceFigureRow(
          t.occurrenceCategory,
          category?.title ?? t.occurrenceUnknownCategory,
        ),
        OccurrenceFigureRow(
          t.planDetailSchedule,
          planRecurrenceText(t, plan.recurrence, locale),
        ),
        OccurrenceFigureRow(t.planDetailTimeZone, plan.recurrence.timeZone),
        OccurrenceFigureRow(t.planDetailReminder, planReminderText(t, plan.reminder)),
        if (plan.hasPayee() && plan.payee.isNotEmpty)
          OccurrenceFigureRow(t.recordsPayeeField, plan.payee),
        if (plan.hasNote() && plan.note.isNotEmpty)
          OccurrenceFigureRow(t.recordsNoteField, plan.note),
        const SizedBox(height: 24),
        Heading(t.planOccurrencesTitle, style: theme.textTheme.titleMedium),
        const SizedBox(height: 8),
        occurrencesAsync.when(
          loading: () => const Center(child: ZenProgressIndicator()),
          error: (error, stack) => LoadErrorView(
            message: t.planOccurrencesLoadError,
            error: error,
            stackTrace: stack,
            onRetry: () => ref.invalidate(planOccurrencesProvider(plan.id)),
            compact: true,
          ),
          data: (answer) {
            final occurrences = answer.value;
            // A plan its devices disagree about has no occurrence to list; say why, beside the
            // list, instead of leaving "nothing is planned" to stand (ADR-163).
            final note = UnsettledPlanNote(leftOut: answer.leavesOut(plan.id));
            if (occurrences.isEmpty) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [note, Text(t.planOccurrencesEmpty)],
              );
            }
            final shown = occurrences.take(planOccurrencesShown).toList();
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                note,
                for (final occurrence in shown)
                  PlanOccurrenceTile(
                    occurrence: occurrence,
                    onTap:
                        () => showZenDetail<void>(
                          context,
                          builder: (_) => OccurrenceDetailScreen(occurrence: occurrence),
                        ),
                  ),
                if (occurrences.length > shown.length)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(t.planOccurrencesMore(occurrences.length - shown.length)),
                  ),
              ],
            );
          },
        ),
      ],
    );
  }
}
