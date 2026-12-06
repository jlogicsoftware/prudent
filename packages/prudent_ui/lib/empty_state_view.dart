import 'package:material_ui/material_ui.dart';
import 'package:zen_ui_widgets/zen_ui_widgets.dart';

/// What a list shows when it has nothing to list: the sentence that says so, and the one action
/// that fills it. Without the button the person is told what is missing and then has to find, in
/// the app bar, an icon that may be named only for a screen reader.
class EmptyStateView extends StatelessWidget {
  const EmptyStateView({
    super.key,
    required this.message,
    required this.actionLabel,
    required this.onAction,
  });

  final String message;
  final String actionLabel;
  final VoidCallback onAction;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(message, textAlign: TextAlign.center),
            const SizedBox(height: 16),
            ZenButton(label: actionLabel, onPressed: onAction),
          ],
        ),
      ),
    );
  }
}
