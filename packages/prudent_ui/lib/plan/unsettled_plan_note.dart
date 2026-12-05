import 'package:material_ui/material_ui.dart';

import '../l10n/generated/prudent_localizations.dart';
import '../unsettled_note.dart';

/// Said on one plan's page when the person's devices disagree about the plan, or about one of its
/// planned transactions, so that the list below leaves out the ones they disagree about — all of the
/// plan's, or only that one's (Prudent Local, ADR-113, ADR-163). It is shown above a list that may
/// still hold the plan's other occurrences, so its words claim no more than that. Draws nothing
/// unless [leftOut].
class UnsettledPlanNote extends StatelessWidget {
  const UnsettledPlanNote({super.key, required this.leftOut});

  /// Whether the plan's occurrences are left out of the list.
  final bool leftOut;

  @override
  Widget build(BuildContext context) {
    if (!leftOut) return const SizedBox.shrink();
    return UnsettledNote(message: PrudentLocalizations.of(context).unsettledPlanNote);
  }
}
