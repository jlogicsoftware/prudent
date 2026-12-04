import 'package:material_ui/material_ui.dart';
import 'package:zen_ui_widgets/zen_ui_widgets.dart';

import '../l10n/generated/prudent_localizations.dart';

/// Says why a budget action was refused, in [text] (one of the `budget…ErrorText` sentences), under
/// [title]. An acknowledgement, so an `AlertDialog` with one button.
Future<void> showBudgetRefusal(BuildContext context, {required String title, required String text}) {
  final t = PrudentLocalizations.of(context);
  return showDialog<void>(
    context: context,
    builder:
        (ctx) => AlertDialog(
          title: Text(title),
          content: Text(text),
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
