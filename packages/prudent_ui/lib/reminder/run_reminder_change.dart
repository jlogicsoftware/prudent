import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:zen_core/zen_core.dart';
import 'package:zen_ui_widgets/zen_ui_widgets.dart';

import '../l10n/generated/prudent_localizations.dart';
import '../log_failure.dart';
import '../providers.dart';
import 'reminder_change_error.dart';
import '../pop_own_route.dart';

/// Runs a reminder change and says whether it was made.
///
/// A refusal is said in a localized sentence ([reminderChangeErrorText]), and the list is fetched
/// again so the screen shows what is stored: a reminder refused with a conflict may have ended
/// elsewhere (confirmed or skipped on another device), and leaving it on screen would be wrong.
Future<bool> runReminderChange(
  BuildContext context,
  WidgetRef ref,
  Future<void> Function() change,
) async {
  final t = PrudentLocalizations.of(context);
  try {
    await change();
    return true;
  } on ZenError catch (error) {
    logFailure('Changing a reminder failed.', error);
    // The screen can be gone by now, and `ref` with it.
    if (ref.context.mounted) ref.invalidate(remindersProvider);
    if (context.mounted && routeIsOpen(context)) {
      await showDialog<void>(
        context: context,
        builder:
            (ctx) => AlertDialog(
              title: Text(t.remindersTitle),
              content: Text(reminderChangeErrorText(t, error)),
              actions: [
                ZenButton(
                  label: t.okay,
                  variant: ZenButtonVariant.text,
                  onPressed: () => Navigator.pop(ctx),
                ),
              ],
            ),
      );
    }
    return false;
  }
}
