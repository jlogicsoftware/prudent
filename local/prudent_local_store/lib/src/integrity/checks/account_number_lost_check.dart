import 'package:zen_core/zen_core.dart';

import '../../../generated/prudent_local/v1/store.pb.dart';
import '../../prudent_local_store.dart';
import '../../write_expect.dart';
import '../integrity_issue.dart';
import '../integrity_runner.dart';
import '../store_snapshot.dart';
import 'repairs.dart';

/// An account number that no account holds, after two devices each cleared it from a different
/// account of a group that had it twice (ADR-157, jlogicsoftware/prudent#339).
///
/// A repair clears the number from one account only while another still holds it (ADR-149), over
/// what its device has received. Two devices that clear different accounts before either hears of
/// the other both pass, and the merge leaves the number nowhere: statement import matches a
/// destination by it, so the person would find out when an import is refused.
///
/// The repair therefore leaves a trace on the account it cleared — the number and who still held it
/// (`Account.cleared_account_number`, `cleared_while_held_by`) — and this check lists a number that
/// nobody holds while an account that was cleared of it has only cleared accounts for keepers. One
/// device that cleared one account and was never contradicted leaves a keeper that holds the number;
/// a keeper changed on purpose afterwards is not cleared, so neither raises anything. Nothing here
/// reads a clock. The number itself never enters an issue's id or facts.
///
/// The trace outlives an edit that gives the account another number (ADR-166), so the cleared set is
/// every account that carries one, whatever number it holds now: the laptop's clear followed by its
/// own new number for that account, against the phone's clear of the other, is the same loss. Only
/// an account with no number now can be given the number back, and with none waiting there is
/// nothing to offer — each account was given another number on purpose — so nothing is raised.
final class AccountNumberLostCheck implements IntegrityCheck {
  const AccountNumberLostCheck();

  @override
  String get name => 'account_number_lost';

  @override
  Iterable<IntegrityIssue> check(StoreSnapshot snapshot, PrudentLocalStore store) sync* {
    final held = {
      for (final a in snapshot.accounts.values)
        if (a.accountNumber.isNotEmpty) a.accountNumber,
    };
    final byNumber = <String, List<Account>>{};
    for (final account in snapshot.accounts.values) {
      if (account.clearedAccountNumber.isEmpty) continue;
      byNumber.putIfAbsent(account.clearedAccountNumber, () => []).add(account);
    }
    for (final MapEntry(key: number, value: cleared) in byNumber.entries) {
      if (held.contains(number)) continue;
      final ids = {for (final a in cleared) a.id};
      final lost = cleared.any(
        (a) => a.clearedWhileHeldBy.isNotEmpty && a.clearedWhileHeldBy.every(ids.contains),
      );
      if (!lost) continue;
      final waiting = [
        for (final a in cleared)
          if (a.accountNumber.isEmpty) a.id,
      ]..sort();
      if (waiting.isEmpty) continue;
      final sorted = ids.toList()..sort();
      yield IntegrityIssue(
        code: 'account.number_lost',
        collection: 'accounts',
        recordId: sorted.first,
        key: sorted.join('+'),
        facts: {'accountIds': sorted.join(',')},
        actions: [
          IntegrityAction.choose(
            'restore_account_number',
            waiting,
            (id) => _restore(store, sorted, id, number),
          ),
          IntegrityAction.now('forget_account_number', () => _forget(store, sorted, number)),
        ],
      );
    }
  }

  /// Gives [number] back to the account [chosen], while nobody holds it and the account is still
  /// waiting for it, and drops the trace of every account of [group] that carries it — as one write,
  /// so no account is left to raise the issue again.
  static Future<ZenResult<Object?>> _restore(
    PrudentLocalStore store,
    List<String> group,
    String chosen,
    String number,
  ) async {
    final batch = StoreBatch(store);
    var restored = false;
    for (final id in group) {
      switch (store.accounts.get(id)) {
        case ZenSuccess(:final data):
          if (data.clearedAccountNumber != number) continue;
          if (id == chosen) {
            restored = true;
            batch.putAccount(
              (data.deepCopy()..accountNumber = number).withoutTrace(),
              expect: Repairs.both(
                Repairs.whileBroken<Account>(
                  (current) =>
                      current.accountNumber.isEmpty &&
                      current.clearedAccountNumber == number &&
                      !_anyHolds(store, number),
                ),
                WriteExpects.asRead(data),
              ),
            );
          } else {
            batch.putAccount(data.deepCopy().withoutTrace(), expect: _dropTrace(store, number, data));
          }
        case ZenFailure(error: ZenNotFoundError()):
          continue;
        case ZenFailure(:final error):
          return ZenResult.err(error);
      }
    }
    if (!restored) return ZenResult.err(Repairs.issueGone);
    return store.writeAll(batch);
  }

  /// Lets the number go: drops the trace of every account of [group] that carries it, as one write,
  /// while nobody holds it.
  static Future<ZenResult<Object?>> _forget(
    PrudentLocalStore store,
    List<String> group,
    String number,
  ) async {
    final batch = StoreBatch(store);
    for (final id in group) {
      switch (store.accounts.get(id)) {
        case ZenSuccess(:final data):
          if (data.clearedAccountNumber != number) continue;
          batch.putAccount(data.deepCopy().withoutTrace(), expect: _dropTrace(store, number, data));
        case ZenFailure(error: ZenNotFoundError()):
          continue;
        case ZenFailure(:final error):
          return ZenResult.err(error);
      }
    }
    if (batch.length == 0) return ZenResult.err(Repairs.issueGone);
    return store.writeAll(batch);
  }

  /// The condition for dropping the trace of [read]: nobody holds [number] now, and the account is
  /// as it was read.
  static WriteExpect<Account> _dropTrace(PrudentLocalStore store, String number, Account read) =>
      Repairs.both(
        Repairs.whileBroken<Account>((_) => !_anyHolds(store, number)),
        WriteExpects.asRead(read),
      );

  /// Whether any account holds [number] now; an account that cannot be read counts as holding it, so
  /// nothing is restored over a guess.
  static bool _anyHolds(PrudentLocalStore store, String number) => switch (store.accounts.list()) {
    ZenSuccess(:final data) => data.any((a) => a.accountNumber == number),
    ZenFailure() => true,
  };
}

extension on Account {
  /// This account with the trace of a cleared number dropped.
  Account withoutTrace() => this
    ..clearClearedAccountNumber()
    ..clearedWhileHeldBy.clear();
}
