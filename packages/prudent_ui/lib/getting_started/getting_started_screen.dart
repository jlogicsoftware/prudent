import 'package:material_ui/material_ui.dart';
import 'package:zen_ui_widgets/zen_ui_widgets.dart';

import '../l10n/generated/prudent_localizations.dart';
import 'getting_started_steps.dart';

/// The guide's steps as a page, opened from Settings: for whoever hid the card on Overview, and for
/// whoever never saw it because they already had accounts.
class GettingStartedScreen extends StatelessWidget {
  const GettingStartedScreen({super.key});

  @override
  Widget build(BuildContext context) => ZenPageScaffold(
    title: PrudentLocalizations.of(context).gettingStartedTitle,
    body: ListView(children: const [GettingStartedSteps()]),
  );
}
