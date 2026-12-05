import 'package:material_ui/material_ui.dart';

/// One line said beside a list or a figure that leaves something out because two of the person's
/// devices disagree about it (Prudent Local, ADR-113, ADR-163): the error colour and a sync-problem
/// icon, so the caveat is never read as part of the figure. The words are the caller's, because what
/// is left out — entries, plans — decides them.
class UnsettledNote extends StatelessWidget {
  const UnsettledNote({super.key, required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = theme.colorScheme.error;
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ExcludeSemantics(child: Icon(Icons.sync_problem, size: 16, color: color)),
          const SizedBox(width: 6),
          Expanded(
            child: Text(message, style: theme.textTheme.bodySmall?.copyWith(color: color)),
          ),
        ],
      ),
    );
  }
}
