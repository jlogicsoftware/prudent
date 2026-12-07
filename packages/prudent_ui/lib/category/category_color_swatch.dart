import 'package:material_ui/material_ui.dart';
import 'package:zen_ui_widgets/zen_ui_widgets.dart';

import 'category_icons.dart';

/// One choice in the category form's colour grid.
///
/// The grid is Prudent's own domain control — `zen_ui_widgets` has no selectable grid — but a
/// screen-specific control still meets the accessibility bar: the [AdaptiveInkWell] makes the swatch
/// reachable by keyboard and shows a visible focus ring.
class CategoryColorSwatch extends StatelessWidget {
  const CategoryColorSwatch({
    super.key,
    required this.color,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final Color color;

  /// The colour's spoken name; the circle alone says nothing to a screen reader.
  final String label;
  final bool selected;
  final VoidCallback onTap;

  /// The circle's diameter; the cell around it stays the grid's full height, so the touch target
  /// is larger than what is drawn.
  static const double _diameter = 26;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    // The state is told in words as well as by the mark: a screen reader cannot see the mark.
    return Semantics(
      button: true,
      selected: selected,
      inMutuallyExclusiveGroup: true,
      label: label,
      child: AdaptiveInkWell(
        onTap: onTap,
        child: Center(
          child: Container(
            width: _diameter,
            height: _diameter,
            decoration: BoxDecoration(
              color: color,
              shape: BoxShape.circle,
              // Every circle has an edge, so white and yellow stay visible on a light theme.
              // The theme's colours, not black, so the edge shows on a dark one too.
              border: Border.all(
                color: selected ? scheme.onSurface : scheme.outline,
                width: selected ? 3 : 1,
              ),
            ),
            // A tick as well as the thicker edge: the edge alone is lost on a dark colour.
            child: selected
                ? Icon(Icons.check, size: 18, color: onCategoryColor(color))
                : null,
          ),
        ),
      ),
    );
  }
}
