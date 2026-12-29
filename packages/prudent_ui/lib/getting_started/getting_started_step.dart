import 'package:material_ui/material_ui.dart';
import 'package:zen_ui_widgets/zen_ui_widgets.dart';

import '../l10n/generated/prudent_localizations.dart';

/// One step of the guide: what it adds, one line on what that is for, and a tick once the ledger
/// has it. A finished step still opens, because adding a second one is as ordinary as the first.
///
/// With no [onTap] the step cannot be taken yet. It is greyed here, since `ZenListRow` greys a
/// disabled row on Material only (jZenDev/jZen#378).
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
    return ZenListRow(
      enabled: onTap != null,
      onTap: onTap,
      leading:
          done
              ? Icon(
                Icons.check_circle,
                color: theme.colorScheme.primary,
                semanticLabel: PrudentLocalizations.of(context).gettingStartedDone,
              )
              : Icon(icon, color: greyed),
      titleContent: Text(title, maxLines: 6, style: TextStyle(color: greyed)),
      // More lines than the row's own two: the hint says what the step needs, so with large type it
      // wraps rather than being cut.
      subtitleContent: Text(hint, maxLines: 12, style: TextStyle(color: greyed)),
    );
  }
}
