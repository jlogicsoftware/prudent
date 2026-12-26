import 'package:material_ui/material_ui.dart';

/// Closes the route [context] belongs to once a request it was waiting for has answered, unless that
/// route is already closing or gone: closed by the person, or by the app when the session ends or a
/// new password is required. A plain `Navigator.pop` would then take the route underneath, which can
/// be the app's only one, and leave nothing on screen. Being `mounted` does not tell the two apart: a
/// closing route stays mounted until its animation ends.
///
/// While the route is open this is `Navigator.pop`: something opened above it is what closes.
void popOwnRoute<T extends Object?>(BuildContext context, [T? result]) {
  if (routeIsOpen(context)) Navigator.pop(context, result);
}

/// Whether the route [context] belongs to is still open, not closing or gone. A dialog about a
/// refused request is shown only then: from a closing page it would open over whatever replaced it,
/// the sign-in page or the new-password screen.
bool routeIsOpen(BuildContext context) => ModalRoute.of(context)?.isActive ?? false;
