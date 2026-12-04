import 'package:material_ui/material_ui.dart';
import 'package:zen_ui_widgets/zen_ui_widgets.dart';

import 'package:prudent_proto/generated/prudent/v1/plans.pb.dart';
import '../l10n/generated/prudent_localizations.dart';
import '../money.dart';
import 'plan_figures.dart';

/// One occurrence of a plan in its detail: the date, where it stands, and its amount. Tapping opens
/// the occurrence, where it can be confirmed, skipped or restored.
///
/// The status is the server's, drawn in words (overdue is worked out in the plan's own calendar
/// day, so this never compares a date with the device's clock).
class PlanOccurrenceTile extends StatelessWidget {
  const PlanOccurrenceTile({super.key, required this.occurrence, required this.onTap});

  final PlanOccurrence occurrence;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = PrudentLocalizations.of(context);
    final locale = Localizations.localeOf(context).toString();
    final overdue = occurrence.status == OccurrenceStatus.OCCURRENCE_STATUS_OVERDUE;
    return ZenListRow(
      leading: Icon(overdue ? Icons.error_outline : Icons.event),
      title: planDateText(occurrence.occurrenceDate, locale),
      subtitle: t.planOccurrenceSubtitle(
        _statusLabel(t, occurrence.status),
        '${formatMinorUnits(occurrence.amountMinor)} ${occurrence.currency}',
      ),
      onTap: onTap,
    );
  }

  static String _statusLabel(PrudentLocalizations t, OccurrenceStatus status) => switch (status) {
    OccurrenceStatus.OCCURRENCE_STATUS_OVERDUE => t.occurrenceStatusOverdue,
    OccurrenceStatus.OCCURRENCE_STATUS_COMPLETED => t.occurrenceStatusCompleted,
    OccurrenceStatus.OCCURRENCE_STATUS_SKIPPED => t.occurrenceStatusSkipped,
    _ => t.occurrenceStatusPlanned,
  };
}
