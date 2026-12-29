import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:shared_preferences/shared_preferences.dart';

import 'getting_started_providers.dart';
import 'shared_preferences_getting_started_store.dart';

/// The override that makes a hidden guide stay hidden after a restart. Awaited before `runApp`, for
/// the reason `loadPersistedLocale` is.
Future<Override> loadPersistedGettingStarted() async {
  final preferences = await SharedPreferences.getInstance();
  return gettingStartedStoreProvider.overrideWithValue(
    SharedPreferencesGettingStartedStore(preferences),
  );
}
