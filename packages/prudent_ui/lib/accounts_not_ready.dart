import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zen_ui_widgets/zen_ui_widgets.dart';

import 'l10n/generated/prudent_localizations.dart';
import 'load_error_view.dart';
import 'providers.dart';

/// What a screen that needs the person's currencies shows until the accounts are known: a
/// spinner while they load and a retry when they could not be loaded, or null once they are
/// there. Without it the empty list that precedes the answer reads as "you have no accounts",
/// which is wrong while loading and misleading after a failure.
///
/// The settings are waited for too, because they hold the main currency that orders the choice
/// of currency: started only after the accounts, they would let the screen ask for another
/// currency first and then switch. A settings failure does not hold the screen back; the
/// currencies are then simply in alphabetical order.
Widget? accountsNotReady(BuildContext context, WidgetRef ref, {required String title}) {
  final accounts = ref.watch(accountsProvider);
  final settings = ref.watch(settingsProvider);
  if (accounts.hasValue && (settings.hasValue || settings.hasError)) {
    return null;
  }
  final t = PrudentLocalizations.of(context);
  if (accounts.hasError) {
    return ZenPageScaffold(
      title: title,
      body: LoadErrorView(
        message: t.accountsLoadError,
        error: accounts.error!,
        stackTrace: accounts.stackTrace,
        onRetry: () => ref.invalidate(accountsProvider),
      ),
    );
  }
  return ZenPageScaffold(title: title, body: const Center(child: ZenProgressIndicator()));
}
