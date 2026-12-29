import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'getting_started_stage.dart';
import 'getting_started_store.dart';

/// Where the guide's stage is kept. In memory by default; both apps' `main` override it with the
/// persisted one (`loadPersistedGettingStarted`).
final gettingStartedStoreProvider = Provider<GettingStartedStore>(
  (ref) => InMemoryGettingStartedStore(),
);

/// The guide's stage on this device. The screen changes first; a failed write is then thrown to the
/// caller, because the stage would not survive a restart.
class GettingStartedNotifier extends Notifier<GettingStartedStage> {
  @override
  GettingStartedStage build() => ref.watch(gettingStartedStoreProvider).read();

  /// The person added their first account, so the guide stays. One that was hidden stays hidden.
  Future<void> begin() async {
    if (state == GettingStartedStage.unseen) await _set(GettingStartedStage.active);
  }

  Future<void> hide() => _set(GettingStartedStage.hidden);

  Future<void> _set(GettingStartedStage stage) async {
    state = stage;
    await ref.read(gettingStartedStoreProvider).write(stage);
  }
}

final gettingStartedProvider = NotifierProvider<GettingStartedNotifier, GettingStartedStage>(
  GettingStartedNotifier.new,
);

/// A row only one app has, shown before the steps: Prudent Local's "Move my data in", which works
/// only into an empty store and so has to be seen before the first account is added. The
/// server-connected app has none.
final gettingStartedLeadProvider = Provider<WidgetBuilder?>((ref) => null);
