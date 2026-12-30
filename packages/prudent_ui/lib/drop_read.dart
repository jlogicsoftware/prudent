import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderOrFamily;

/// Drops an answer another provider holds, so it is read again: what a change to one kind of data does
/// to the figures calculated from it.
extension DropRead on Ref {
  /// `Ref.invalidate` without its rule that [provider] be among the caller's `dependencies`. Every
  /// provider of a person's data names those (ADR-197), and two of them drop each other — deleting an
  /// account with its records drops the records, and adding a record drops the balances — which
  /// `dependencies` cannot say, being a list each of two constants would need the other for. Dropping
  /// is not depending: nothing is read here, and [provider] is found in the same person's scope. When
  /// that scope is already gone there is nothing to drop, and this does nothing.
  void dropRead(ProviderOrFamily provider) => container.invalidate(provider);
}
