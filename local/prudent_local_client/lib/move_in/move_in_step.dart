import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:prudent_local_store/prudent_local_store.dart' show MoveIn;
import 'package:prudent_ui/getting_started/getting_started_step.dart';
import 'package:prudent_ui/providers.dart';
import 'package:zen_ui_widgets/zen_ui_widgets.dart';

import '../app/local_providers.dart';
import '../l10n/generated/local_localizations.dart';
import '../screens/move_in_screen.dart';

/// "Move my data in" ahead of the getting-started steps (ADR-196), only while a move is still
/// possible: it needs a store that holds nothing at all (ADR-123), and the guide's own first step
/// ends that.
class MoveInStep extends ConsumerWidget {
  const MoveInStep({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Not read for its value: every change of the store reads the accounts again (`LocalRoot`), so
    // this row is built again and asks the store afresh.
    ref.watch(accountsProvider);
    if (!MoveIn(ref.watch(localSessionProvider).prudent).possible) return const SizedBox.shrink();
    final t = LocalLocalizations.of(context);
    return GettingStartedStep(
      icon: Icons.move_to_inbox_outlined,
      title: t.moveInTitle,
      hint: t.gettingStartedMoveInHint,
      onTap: () => showZenDetail<void>(context, builder: (_) => const MoveInScreen()),
    );
  }
}
