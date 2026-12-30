import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:shared_preferences/shared_preferences.dart';

import 'getting_started_providers.dart';
import 'getting_started_stage.dart';
import 'shared_preferences_getting_started_store.dart';

/// The override that makes a hidden guide stay hidden after a restart. Awaited before `runApp`, for
/// the reason `loadPersistedLocale` is.
Future<Override> loadPersistedGettingStarted() async {
  final preferences = await SharedPreferences.getInstance();
  return gettingStartedStoreProvider.overrideWithValue(
    SharedPreferencesGettingStartedStore(preferences),
  );
}

/// `GettingStartedNotifier.end` for an app that is not running yet, so has no provider to ask:
/// Prudent Local erasing a copy it could not open.
Future<void> endPersistedGettingStarted() async {
  final store = SharedPreferencesGettingStartedStore(await SharedPreferences.getInstance());
  if (store.read() == GettingStartedStage.active) await store.write(GettingStartedStage.unseen);
}
