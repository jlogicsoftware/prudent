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

  /// How many times [end] was called, whatever the stage was then.
  int _ends = 0;

  /// To call before the person's first account is saved. The answer is what keeps the guide, to call
  /// once it is saved: the server may answer after the person closed the form and signed out, and the
  /// guide must not then begin for whoever signs in next. One that was hidden stays hidden.
  Future<void> Function() beginning() {
    final ends = _ends;
    return () async {
      if (ends == _ends && state == GettingStartedStage.unseen) {
        await _set(GettingStartedStage.active);
      }
    };
  }

  Future<void> hide() => _set(GettingStartedStage.hidden);

  /// The ledger the guide was started over is no longer the one shown here: the session ended, or
  /// this device's copy was erased. Accounts that turn up next were not added with the guide, so it
  /// is not kept for them. One that was hidden stays hidden.
  Future<void> end() async {
    _ends++;
    if (state == GettingStartedStage.active) await _set(GettingStartedStage.unseen);
  }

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
