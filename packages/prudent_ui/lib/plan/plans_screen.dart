import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:zen_ui_widgets/zen_ui_widgets.dart';

import '../l10n/generated/prudent_localizations.dart';
import '../load_error_view.dart';
import '../providers.dart';
import 'plan_detail_screen.dart';
import 'plan_form.dart';
import 'plan_tile.dart';

/// Every planned transaction the person has — one-off or on a schedule (M2) — with a way to add
/// one. A plan opens to its detail, where it is edited or deleted and its occurrences are reached.
///
/// A plan is expected money, not a transaction: nothing here moves a balance until one of its
/// occurrences is confirmed (ADR-040). The list is the server's, in the order it gave, and is read
/// again after every change made through [PlanActions].
class PlansScreen extends ConsumerWidget {
  const PlansScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = PrudentLocalizations.of(context);
    final plansAsync = ref.watch(plansProvider);

    // The detail opens beside the list on a wide host and as a page on a narrow one (ADR-061).
    return ZenDetailHost(
      child: Builder(
        builder:
            (context) => ZenPageScaffold(
              title: t.plansTitle,
              actions: [
                ZenIconButton(
                  icon: Icons.add,
                  label: t.planNew,
                  onPressed:
                      () => showAdaptivePresentation<void>(
                        context,
                        builder: (_) => const PlanForm(),
                      ),
                ),
              ],
              body: plansAsync.when(
                loading: () => const Center(child: ZenProgressIndicator()),
                error: (error, stack) => LoadErrorView(
                  message: t.plansLoadError,
                  error: error,
                  stackTrace: stack,
                  onRetry: () => ref.invalidate(plansProvider),
                ),
                data: (plans) {
                  if (plans.isEmpty) {
                    return Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Text(
                          t.plansEmpty,
                          textAlign: TextAlign.center,
                          style: Theme.of(context).textTheme.bodyLarge,
                        ),
                      ),
                    );
                  }
                  return RefreshIndicator(
                    onRefresh: () async => ref.refresh(plansProvider.future),
                    child: ListView(
                      children: [
                        for (final plan in plans)
                          PlanTile(
                            plan: plan,
                            onTap:
                                () => showZenDetail<void>(
                                  context,
                                  builder: (_) => PlanDetailScreen(planId: plan.id),
                                ),
                          ),
                      ],
                    ),
                  );
                },
              ),
            ),
      ),
    );
  }
}
