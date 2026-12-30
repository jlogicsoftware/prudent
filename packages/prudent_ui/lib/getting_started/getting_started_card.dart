import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zen_ui_widgets/zen_ui_widgets.dart';

import '../heading.dart';
import '../l10n/generated/prudent_localizations.dart';
import 'getting_started_providers.dart';
import 'getting_started_steps.dart';

/// The guide on Overview: the steps, and a button that hides it for good on this device. Hiding says
/// where the steps are still found, since the card is gone the moment it is tapped.
class GettingStartedCard extends ConsumerWidget {
  const GettingStartedCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = PrudentLocalizations.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              child: Heading(
                t.gettingStartedTitle,
                style: Theme.of(context).textTheme.headlineSmall,
              ),
            ),
            const GettingStartedSteps(),
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: ZenButton(
                  label: t.gettingStartedHide,
                  variant: ZenButtonVariant.text,
                  onPressed: () {
                    showZenMessage(context, t.gettingStartedHidden);
                    // A failed write is not swallowed, it reaches the error zone: the card would be
                    // back after a restart.
                    unawaited(ref.read(gettingStartedProvider.notifier).hide());
                  },
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
