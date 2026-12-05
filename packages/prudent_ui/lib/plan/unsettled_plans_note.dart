import 'package:material_ui/material_ui.dart';

import '../l10n/generated/prudent_localizations.dart';
import '../unsettled_note.dart';

/// Said beside a list of planned occurrences or reminders that leaves something out: from how many
/// plans, because the person's devices disagree about the plan, or about one of its planned
/// transactions, so no list shows and no planned cash flow counts what they disagree about until it is
/// settled (Prudent Local, ADR-113, ADR-163). Draws nothing when [count] is
/// zero, which is always the case for the server-connected app.
class UnsettledPlansNote extends StatelessWidget {
  const UnsettledPlansNote({super.key, required this.count});

  /// How many plans the list leaves out.
  final int count;

  @override
  Widget build(BuildContext context) {
    if (count == 0) return const SizedBox.shrink();
    return UnsettledNote(message: PrudentLocalizations.of(context).unsettledPlansNote(count));
  }
}
