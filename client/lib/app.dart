import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:zen_ui_identity/zen_ui_identity.dart';
import 'package:zen_ui_navigation/zen_ui_navigation.dart';
import 'package:zen_ui_widgets/zen_ui_widgets.dart';

import 'package:prudent_ui/l10n/generated/prudent_localizations.dart';
import 'auth/person_scope.dart';
import 'l10n/pl_identity_delegate.dart';
import 'package:prudent_ui/l10n/pl_navigation_delegate.dart';
import 'package:prudent_ui/l10n/pl_widgets_delegate.dart';
import 'package:prudent_ui/providers.dart';
import 'app_root.dart';

/// The root of Prudent. Routes on the identity session: anonymous -> the auth flow,
/// authenticated -> the home shell. The whole app sits behind login (docs/prudent-migration-plan.md
/// "is the whole app behind login" — yes, decided for this phase): there is no signed-out screen
/// besides the auth flow itself.
class PrudentApp extends ConsumerWidget {
  const PrudentApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return MaterialApp(
      title: 'Prudent',
      locale: ref.watch(localeProvider),
      // Per-package generation (jZen ADR-009): Prudent registers its own delegate plus one per
      // localized framework package it renders. `prudentPlIdentityDelegate` /
      // `prudentPlNavigationDelegate` come FIRST — Localizations takes the first delegate per
      // type that supports the locale — so Prudent's own Polish wins over the framework's
      // degrading English fallback (`identityLocaleDelegate` / `navigationLocaleDelegate`,
      // composed after them, still needed for {en, uk} and as the fallback for any locale
      // Prudent's own delegate declines). `zen_ui_widgets` is composed the same way: its amount
      // and date fields read their own strings, and without a delegate the first one to render
      // throws.
      localizationsDelegates: [
        ...PrudentLocalizations.localizationsDelegates,
        prudentPlIdentityDelegate,
        identityLocaleDelegate,
        prudentPlNavigationDelegate,
        navigationLocaleDelegate,
        prudentPlWidgetsDelegate,
        zenWidgetsLocaleDelegate,
        // Flutter 3.50: material_ui's MaterialApp looks up ITS OWN Material, Cupertino and Widgets
        // localizations, and the generated list above still registers the SDK's (ADR-099).
        ...GlobalMaterialLocalizations.delegates,
      ],
      supportedLocales: [for (final tag in prudentSupportedLocales) Locale(tag)],
      theme: _theme(Brightness.light),
      darkTheme: _theme(Brightness.dark),
      // Above the Navigator, so that every route reads the signed-in person's own data (ADR-197).
      builder: (_, child) => PersonScope(child: child!),
      home: const ZenAuthLinkListener(child: AppRoot()),
    );
  }

  ThemeData _theme(Brightness brightness) {
    final scheme = ColorScheme.fromSeed(seedColor: Colors.green, brightness: brightness);
    return ThemeData(
      colorScheme: scheme,
      useMaterial3: true,
      pageTransitionsTheme: ZenPageTransitions.theme,
      extensions: [
        IdentityThemeExtension(
          successColor: Colors.green,
          errorColor: scheme.error,
          warningColor: Colors.orange,
          brandColor: scheme.primary,
          surfaceColor: scheme.surface,
          titleStyle: const TextStyle(fontSize: 24, fontWeight: FontWeight.bold),
          subtitleStyle: TextStyle(fontSize: 14, color: scheme.onSurfaceVariant),
        ),
      ],
    );
  }
}
