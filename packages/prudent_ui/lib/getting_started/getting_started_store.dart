import 'getting_started_stage.dart';

/// How the guide's stage is remembered across launches: a preference of the device, like the
/// language, not part of the ledger. What has been done is never stored; it is read from the ledger.
abstract interface class GettingStartedStore {
  GettingStartedStage read();

  Future<void> write(GettingStartedStage stage);
}

/// Remembers for the life of the object only: the default, and what tests use.
class InMemoryGettingStartedStore implements GettingStartedStore {
  InMemoryGettingStartedStore([this._stage = GettingStartedStage.unseen]);

  GettingStartedStage _stage;

  @override
  GettingStartedStage read() => _stage;

  @override
  Future<void> write(GettingStartedStage stage) async => _stage = stage;
}
