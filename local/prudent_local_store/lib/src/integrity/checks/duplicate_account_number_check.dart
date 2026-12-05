import 'package:protobuf/protobuf.dart' show GeneratedMessageGenericExtensions;
import 'package:zen_core/zen_core.dart';

import '../../prudent_local_store.dart';
import '../../write_expect.dart';
import '../integrity_issue.dart';
import '../integrity_runner.dart';
import '../store_snapshot.dart';
import 'repairs.dart';

/// Two or more accounts with one account number.
///
/// An account number is unique per person (ADR-090; a unique index, `account_number.sql:27`, phase-0
/// §0.3 row 5.9): it is what an imported statement is matched to. Two devices can each give the number
/// to a different account, so the person clears it on all but one. The issue names the accounts by id
/// only; the number itself never enters an issue's id or facts.
final class DuplicateAccountNumberCheck implements IntegrityCheck {
  const DuplicateAccountNumberCheck();

  @override
  String get name => 'duplicate_account_number';

  @override
  Iterable<IntegrityIssue> check(StoreSnapshot snapshot, PrudentLocalStore store) sync* {
    final byNumber = <String, List<String>>{};
    for (final account in snapshot.accounts.values) {
      if (account.accountNumber.isEmpty) continue;
      byNumber.putIfAbsent(account.accountNumber, () => []).add(account.id);
    }
    for (final MapEntry(key: number, value: ids) in byNumber.entries) {
      if (ids.length < 2) continue;
      ids.sort();
      yield IntegrityIssue(
        code: 'account.number_duplicate',
        collection: 'accounts',
        recordId: ids.first,
        key: ids.join('+'),
        facts: {'accountIds': ids.join(',')},
        actions: [
          IntegrityAction.choose('clear_account_number', ids, (id) {
            return switch (store.accounts.get(id)) {
              ZenSuccess(:final data) => store.putAccount(
                // The trace (ADR-157): which number this repair took from the account and who still
                // held it, so that two devices that each cleared a different account of the group
                // are found afterwards (`AccountNumberLostCheck`) instead of leaving no one with it.
                data.deepCopy()
                  ..clearAccountNumber()
                  ..clearedAccountNumber = number
                  // An account that kept an older trace through an edit (ADR-166) takes a new one.
                  ..clearedWhileHeldBy.clear()
                  ..clearedWhileHeldBy.addAll(_holders(store, ids, id, number)),
                // Another account must still hold the number, or clearing this one would leave no
                // account with it (ADR-149); and this one must still hold the number being cleared.
                expect: Repairs.both(
                  (current) => current != null && current.accountNumber == number
                      ? Repairs.anotherOfGroup(
                          store.accounts,
                          ids,
                          id,
                          live: (other) => other.accountNumber == number,
                        )
                      : Repairs.issueGone,
                  WriteExpects.asRead(data),
                ),
              ),
              ZenFailure(:final error) => Future.value(ZenResult.err(error)),
            };
          }),
        ],
      );
    }
  }

  /// The accounts of [group] other than [cleared] that hold [number] now: the ones the repair leaves
  /// it with, in id order.
  static List<String> _holders(
    PrudentLocalStore store,
    List<String> group,
    String cleared,
    String number,
  ) => [
    for (final id in group)
      if (id != cleared && store.accounts.get(id).dataOrNull?.accountNumber == number) id,
  ]..sort();
}
