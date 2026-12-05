import 'package:material_ui/material_ui.dart';
import 'package:zen_ui_store/zen_ui_store.dart';

import '../core/local_session.dart';
import '../l10n/generated/local_localizations.dart';
import 'sync_problem_text.dart';

/// Why sync is stopped, if it is: the transport's own status in words the person can act on
/// (`zen_ui_store`'s banner), or the reason no transport could be started at all.
class SyncStatusSlot extends StatelessWidget {
  const SyncStatusSlot({super.key, required this.session});

  final LocalSession session;

  @override
  Widget build(BuildContext context) {
    final transport = session.transport;
    if (transport != null) return ZenSyncStatusBanner(transport: transport);
    final problem = session.syncProblem;
    if (problem == null) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    return Semantics(
      liveRegion: true,
      child: Container(
        width: double.infinity,
        color: scheme.errorContainer,
        padding: const EdgeInsets.all(12),
        child: Text(
          // Worded by the kind of problem, in the person's language; the error's own English text is
          // logged by the session and never shown (ADR-161, ADR-147).
          syncProblemText(LocalLocalizations.of(context), problem),
          style: TextStyle(color: scheme.onErrorContainer),
        ),
      ),
    );
  }
}
