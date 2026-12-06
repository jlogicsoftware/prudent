import 'package:material_ui/material_ui.dart';

/// The sentence a form shows when saving failed, in the error colour. It is a live region, so a
/// screen reader announces it when it appears instead of leaving the user on a button that did
/// nothing.
class FormErrorText extends StatelessWidget {
  const FormErrorText(this.message, {super.key});

  final String message;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      liveRegion: true,
      child: Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Text(
          message,
          style: TextStyle(color: Theme.of(context).colorScheme.error),
        ),
      ),
    );
  }
}
