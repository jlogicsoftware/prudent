import 'package:material_ui/material_ui.dart';

/// A title that a screen reader can jump to: it is announced as a heading, so a person who
/// cannot see the layout can move between a sheet's or a page's sections instead of listening
/// through every row. Use it for a title of a page, sheet or section, not for a row's own name.
class Heading extends StatelessWidget {
  const Heading(this.text, {super.key, this.style, this.textAlign});

  final String text;
  final TextStyle? style;
  final TextAlign? textAlign;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      header: true,
      child: Text(text, style: style, textAlign: textAlign),
    );
  }
}
