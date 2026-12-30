import 'package:material_ui/material_ui.dart';
import 'package:zen_ui_widgets/zen_ui_widgets.dart';

import '../l10n/generated/prudent_localizations.dart';

/// One step of the guide: what it adds, one line on what that is for, and a tick once the ledger
/// has it. A finished step still opens, because adding a second one is as ordinary as the first.
///
/// With no [onTap] the step cannot be taken yet. It is greyed here, since `ZenListRow` greys a
/// disabled row on Material only, and called a button here, since a disabled `ZenListRow` is not one
/// and a browser then reads it as plain text, not as something unavailable (jZenDev/jZen#378).
class GettingStartedStep extends StatelessWidget {
  const GettingStartedStep({
    super.key,
    required this.icon,
    required this.title,
    required this.hint,
    required this.onTap,
    this.done = false,
  });

  final IconData icon;
  final String title;
  final String hint;
  final VoidCallback? onTap;
  final bool done;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final greyed = onTap == null ? theme.disabledColor : null;
    // On Apple platforms a row whose hint wraps has no space of its own above or below it, and the
    // hint would run into the next step's title.
    final step = Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: ZenListRow(
        enabled: onTap != null,
        onTap: onTap,
        leading: done
            ? Icon(
                Icons.check_circle,
                color: theme.colorScheme.primary,
                semanticLabel: PrudentLocalizations.of(context).gettingStartedDone,
              )
            : Icon(icon, color: greyed),
        titleContent: Text(title, maxLines: 6, style: TextStyle(color: greyed)),
        // More lines than the row's own two: the hint is what explains the step, so with large type it
        // wraps rather than being cut.
        subtitleContent: Text(hint, maxLines: 12, style: TextStyle(color: greyed)),
      ),
    );
    return onTap == null ? MergeSemantics(child: Semantics(button: true, child: step)) : step;
  }
}
