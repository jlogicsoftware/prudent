import 'package:material_ui/material_ui.dart';

import '../l10n/generated/prudent_localizations.dart';
import '../unsettled_note.dart';

/// Said beside a balance that leaves something out: how many entries the person's devices disagree
/// about, which no figure counts until they are settled (Prudent Local, ADR-113). Never a bare
/// number that silently drops money. Draws nothing when [count] is zero, which is always the case
/// for the server-connected app.
class UnsettledBalanceNote extends StatelessWidget {
  const UnsettledBalanceNote({super.key, required this.count});

  /// How many records, transfers, opening amounts or whole accounts (ADR-200) the figure leaves out.
  final int count;

  @override
  Widget build(BuildContext context) {
    if (count == 0) return const SizedBox.shrink();
    return UnsettledNote(message: PrudentLocalizations.of(context).unsettledBalanceNote(count));
  }
}
