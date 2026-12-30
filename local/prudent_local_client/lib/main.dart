import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:path_provider/path_provider.dart';
import 'package:prudent_ui/getting_started/persisted_getting_started.dart';
import 'package:prudent_ui/locale/persisted_locale.dart';
import 'package:zen_core/zen_core.dart';
import 'package:zen_ui_lock/zen_ui_lock.dart';

import 'app/erase_and_start.dart';
import 'app/local_composition.dart';
import 'app/prudent_local_app.dart';
import 'app/start_failed_app.dart';
import 'core/local_boot.dart';

/// Prudent Local: no server, no sign-in. The app opens its own encrypted store and syncs it through
/// the transport its build names (ADR-101, jZen ADR-073). Nothing here reaches a server; the
/// pubspec has no package that could (`task verify:boundaries`, check F).
Future<void> main() async {
  // Plugins (the keystore, the data directory) are reached over platform channels.
  WidgetsFlutterBinding.ensureInitialized();
  // `intl`'s DateFormat needs symbol data for uk and pl, which the shared screens format dates in.
  await initializeDateFormatting();
  await _start();
}

Future<void> _start() async {
  // Before the first frame, so the app opens in the language last chosen, not in English.
  final persistedLocale = await loadPersistedLocale();
  final persistedGettingStarted = await loadPersistedGettingStarted();
  final storage = ZenSecureLockStorage();
  switch (await bootPrudentLocal(secrets: storage)) {
    case ZenSuccess(:final data):
      runApp(
        ProviderScope(
          overrides: [
            ...localOverrides(
              session: data.session,
              lock: data.lock,
              storage: storage,
            ),
            persistedLocale,
            persistedGettingStarted,
          ],
          child: const PrudentLocalApp(),
        ),
      );
    case ZenFailure(:final error):
      // A ProviderScope with nothing in it: the failure page reads no provider, and the analyzer's
      // riverpod rule wants every app rooted in one.
      runApp(
        ProviderScope(
          child: StartFailedApp(
            error: error,
            onRetry: _start,
            onErase: () => eraseAndStart(
              directory: _storeDirectory,
              start: _start,
            ),
          ),
        ),
      );
  }
}

Future<Directory> _storeDirectory() async {
  final support = await getApplicationSupportDirectory();
  return Directory('${support.path}${Platform.pathSeparator}prudent_local');
}
