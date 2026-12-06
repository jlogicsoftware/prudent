import 'package:material_ui/material_ui.dart';
import 'package:zen_ui_widgets/zen_ui_widgets.dart';

import '../l10n/generated/prudent_localizations.dart';

/// Asks whether to throw an unfinished import away, and answers true only when the person says so.
/// Discarding deletes the rows the session holds and cannot be taken back, so it is never one tap.
Future<bool> confirmImportDiscard(BuildContext context) async {
  final t = PrudentLocalizations.of(context);
  final yes = await showDialog<bool>(
    context: context,
    builder:
        (ctx) => AlertDialog(
          title: Text(t.importDiscardTitle),
          content: Text(t.importDiscardBody),
          actions: [
            ZenButton(
              label: t.cancel,
              variant: ZenButtonVariant.text,
              onPressed: () => Navigator.pop(ctx, false),
            ),
            ZenButton(
              label: t.importDiscardAction,
              variant: ZenButtonVariant.text,
              onPressed: () => Navigator.pop(ctx, true),
            ),
          ],
        ),
  );
  return yes == true;
}
