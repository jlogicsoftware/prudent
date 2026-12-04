import 'package:material_ui/material_ui.dart';
import 'package:zen_ui_widgets/zen_ui_widgets.dart';

import 'package:prudent_proto/generated/prudent/v1/plans.pb.dart';
import '../l10n/generated/prudent_localizations.dart';
import 'plan_figures.dart';

/// One plan in the list: its title, its signed amount, when it repeats, and whether a reminder is
/// on. The reminder is said in words in the subtitle as well as by the bell, so it does not rest on
/// an icon alone.
class PlanTile extends StatelessWidget {
  const PlanTile({super.key, required this.plan, required this.onTap});

  final Plan plan;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = PrudentLocalizations.of(context);
    final locale = Localizations.localeOf(context).toString();
    return ZenListRow(
      leading: Icon(
        plan.reminder.enabled ? Icons.notifications_active : Icons.event_repeat,
      ),
      title: plan.title,
      subtitle:
          '${planAmountText(plan)} · ${planRecurrenceText(t, plan.recurrence, locale)}\n'
          '${planReminderText(t, plan.reminder)}',
      onTap: onTap,
    );
  }
}
