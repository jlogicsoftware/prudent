import 'package:material_ui/material_ui.dart';

import '../l10n/generated/prudent_localizations.dart';

/// The spoken name of a colour in the category form's palette. A colour outside the palette (the
/// wire carries any ARGB value, proto/prudent/v1/categories.proto) is "custom", never a guess at
/// the nearest name.
String categoryColorName(PrudentLocalizations t, Color color) {
  if (color == Colors.blue) return t.categoryColorBlue;
  if (color == Colors.red) return t.categoryColorRed;
  if (color == Colors.green) return t.categoryColorGreen;
  if (color == Colors.yellow) return t.categoryColorYellow;
  if (color == Colors.deepPurple) return t.categoryColorPurple;
  if (color == Colors.orange) return t.categoryColorOrange;
  if (color == Colors.cyanAccent) return t.categoryColorCyan;
  if (color == Colors.brown) return t.categoryColorBrown;
  if (color == Colors.tealAccent) return t.categoryColorTeal;
  if (color == Colors.white) return t.categoryColorWhite;
  return t.categoryColorOther;
}

/// The spoken name of an icon in the category form's icon grid, by its wire `icon_key`.
String categoryIconName(PrudentLocalizations t, String iconKey) =>
    switch (iconKey) {
      'work' => t.categoryIconWork,
      'leisure' => t.categoryIconLeisure,
      'food' => t.categoryIconFood,
      'restaurant' => t.categoryIconRestaurant,
      'medicine' => t.categoryIconMedicine,
      _ => t.categoryIconOther,
    };
