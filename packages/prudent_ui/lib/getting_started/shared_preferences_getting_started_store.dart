import 'package:shared_preferences/shared_preferences.dart';

import 'getting_started_stage.dart';
import 'getting_started_store.dart';

/// Keeps the guide's stage in the platform's preferences. The instance is loaded before `runApp`,
/// so [read] answers for the first frame and a hidden guide never flashes.
final class SharedPreferencesGettingStartedStore implements GettingStartedStore {
  SharedPreferencesGettingStartedStore(this._preferences);

  static const String key = 'prudent.getting_started';

  final SharedPreferences _preferences;

  /// A value no version wrote reads as [GettingStartedStage.unseen], which shows the guide only over
  /// an empty ledger.
  @override
  GettingStartedStage read() =>
      GettingStartedStage.values.asNameMap()[_preferences.getString(key)] ??
      GettingStartedStage.unseen;

  @override
  Future<void> write(GettingStartedStage stage) async {
    if (!await _preferences.setString(key, stage.name)) {
      throw StateError('The state of the getting-started guide could not be saved on this device.');
    }
  }
}
