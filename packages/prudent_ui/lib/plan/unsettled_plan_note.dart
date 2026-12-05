import 'package:material_ui/material_ui.dart';

import '../l10n/generated/prudent_localizations.dart';
import '../unsettled_note.dart';

/// Said on one plan's page when its list of occurrences is empty because the person's devices
/// disagree about that plan (Prudent Local, ADR-113, ADR-163). Draws nothing unless [leftOut].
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
