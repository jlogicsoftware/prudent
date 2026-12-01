import 'package:fixnum/fixnum.dart';
import 'package:protobuf/protobuf.dart';
import 'package:zen_core/zen_core.dart';
import 'package:zen_store/zen_store.dart';

import '../../../generated/prudent_local/v1/store.pb.dart';
import '../../derived_ids.dart';
import '../../prudent_local_store.dart';
import '../../write_expect.dart';
import '../integrity_issue.dart';
import '../store_snapshot.dart';

/// The actions the store-model checks offer, each one ordinary write through [PrudentLocalStore]'s
/// rules — so a repair can be refused like any other write, and is then shown, never retried.
///
/// A delete acts on the record as it stands when the store runs it; one that removes a record of a
/// group and keeps the others also requires one of the others to be there still ([anotherOfGroup]).
/// A repair that writes a value carries what it was built from as its precondition (ADR-115): an
/// edit from the record as it was read when the person acted, a re-creation from "still deleted" —
/// so a sync arriving in between is never written over (a record another device restored is not
/// reset to the defaults here).
abstract final class Repairs {
  static IntegrityAction deleteRecord(PrudentLocalStore store, String id) =>
      IntegrityAction.now('delete_record', () => store.deleteRecord(id));

  static IntegrityAction deleteTransfer(PrudentLocalStore store, String id) =>
      IntegrityAction.now('delete_transfer', () => store.deleteTransfer(id));

  static IntegrityAction deletePlan(PrudentLocalStore store, String id) =>
      IntegrityAction.now('delete_plan', () => store.deletePlan(id));

  static IntegrityAction deleteBudget(PrudentLocalStore store, String id) =>
      IntegrityAction.now('delete_budget', () => store.deleteBudget(id));

  static IntegrityAction deleteAccountCurrency(PrudentLocalStore store, String id) =>
      IntegrityAction.now('delete_account_currency', () => store.deleteAccountCurrency(id));

  /// Re-creates a deleted account under its old id, with the name the person gives. The store keeps
  /// no content of a deleted record (a tombstone), so only the name can be asked for; the rest takes
  /// the defaults of a new account and can be edited afterwards.
  static IntegrityAction recreateAccount(PrudentLocalStore store, String id) =>
      IntegrityAction.withText(
        'recreate_account',
        (name) => store.putAccount(
          Account(
            id: id,
            name: name.trim(),
            active: true,
            includeInTotal: true,
            includeInOverview: true,
          ),
          expect: WriteExpects.asRead(null),
        ),
      );

  /// Re-creates a deleted category under its old id, with the title the person gives.
  static IntegrityAction recreateCategory(PrudentLocalStore store, String id) =>
      IntegrityAction.withText(
        'recreate_category',
        (title) => store.putCategory(
          Category(id: id, title: title.trim()),
          expect: WriteExpects.asRead(null),
        ),
      );

  /// Gives [currency] to [accountId] with an opening amount of zero, after its other currencies.
  static IntegrityAction addCurrency(
    PrudentLocalStore store,
    StoreSnapshot snapshot,
    String accountId,
    String currency,
  ) {
    final position = snapshot.accountCurrencies.values
        .where((c) => c.accountId == accountId)
        .length;
    return IntegrityAction.now(
      'add_currency',
      () => store.putAccountCurrency(
        AccountCurrency(
          id: DerivedIds.accountCurrency(accountId, currency),
          accountId: accountId,
          currency: currency,
          openingMinor: Int64.ZERO,
          position: position,
        ),
        // Another device may have added the currency meanwhile, with an opening of its own.
        expect: WriteExpects.asRead(null),
      ),
    );
  }

  /// Moves the record to one of [accountIds], keeping its currency and amount (one posting, so the
  /// three change together). Null when there is nowhere to move it.
  static IntegrityAction? moveRecordToAccount(
    PrudentLocalStore store,
    Record record,
    Iterable<String> accountIds,
  ) {
    final choices = accountIds.where((id) => id != record.posting.accountId).toList()..sort();
    if (choices.isEmpty) return null;
    return IntegrityAction.choose(
      'move_to_account',
      choices,
      (accountId) => _write(
        store.records.get(record.id),
        (current) => store.putRecord(
          current.deepCopy()..posting = (current.posting.deepCopy()..accountId = accountId),
          expect: WriteExpects.asRead(current),
        ),
      ),
    );
  }

  /// Files the record under one of [categoryIds]. Null when there is no other category.
  static IntegrityAction? moveRecordToCategory(
    PrudentLocalStore store,
    Record record,
    Iterable<String> categoryIds,
  ) {
    final choices = categoryIds.where((id) => id != record.categoryId).toList()..sort();
    if (choices.isEmpty) return null;
    return IntegrityAction.choose(
      'move_to_category',
      choices,
      (categoryId) => _write(
        store.records.get(record.id),
        (current) => store.putRecord(
          current.deepCopy()..categoryId = categoryId,
          expect: WriteExpects.asRead(current),
        ),
      ),
    );
  }

  static IntegrityAction? movePlanToAccount(
    PrudentLocalStore store,
    Plan plan,
    Iterable<String> accountIds,
  ) {
    final choices = accountIds.where((id) => id != plan.posting.accountId).toList()..sort();
    if (choices.isEmpty) return null;
    return IntegrityAction.choose(
      'move_to_account',
      choices,
      (accountId) => _write(
        store.plans.get(plan.id),
        (current) => store.putPlan(
          current.deepCopy()..posting = (current.posting.deepCopy()..accountId = accountId),
          expect: WriteExpects.asRead(current),
        ),
      ),
    );
  }

  static IntegrityAction? movePlanToCategory(
    PrudentLocalStore store,
    Plan plan,
    Iterable<String> categoryIds,
  ) {
    final choices = categoryIds.where((id) => id != plan.categoryId).toList()..sort();
    if (choices.isEmpty) return null;
    return IntegrityAction.choose(
      'move_to_category',
      choices,
      (categoryId) => _write(
        store.plans.get(plan.id),
        (current) => store.putPlan(
          current.deepCopy()..categoryId = categoryId,
          expect: WriteExpects.asRead(current),
        ),
      ),
    );
  }

  /// The ids of live, unarchived categories — where a record or plan may be filed.
  static Iterable<String> fileableCategories(StoreSnapshot snapshot) =>
      snapshot.categories.values.where((c) => !c.archived).map((c) => c.id);

  /// The ids of live, active accounts — where money may be moved.
  static Iterable<String> activeAccounts(StoreSnapshot snapshot) =>
      snapshot.accounts.values.where((a) => a.active).map((a) => a.id);

  /// The precondition of a repair that removes one record of [group] and keeps the others — one of
  /// several corrections deleted, one of several resets taken back: a record of the group other than
  /// [chosen] must still be there, and [live]. Another device may have settled the issue since it
  /// was shown, removing the others, and [chosen] would then be the last one.
  ///
  /// Call it from the write's own precondition, never before the write: it must see what a sync
  /// delivered while the write waited for its turn. A record that cannot be read does not count as
  /// one that is there: met before a live one, it refuses the repair with its error. The check holds
  /// only against what this device has received: two devices that each remove a different record
  /// before either hears of the other's both pass it. For corrections the delete also marks the ones
  /// it keeps, so the merge asks about them (`CorrectionIntentCheck`, ADR-148); two resets taken
  /// back that way are still both taken back.
  static ZenError? anotherOfGroup<T extends GeneratedMessage>(
    ZenCollection<T> collection,
    List<String> group,
    String chosen, {
    bool Function(T record)? live,
  }) {
    for (final id in group) {
      if (id == chosen) continue;
      switch (collection.get(id)) {
        case ZenSuccess(:final data):
          if (live?.call(data) ?? true) return null;
        case ZenFailure(error: ZenNotFoundError()):
          break;
        case ZenFailure(:final error):
          return error;
      }
    }
    return const ZenConflictError(
      'The others offered with this one are gone, so nothing was changed; look at it again.',
      internalData: {'code': IntegrityRefusals.groupGone},
    );
  }

  /// Applies [write] to the record as it stands *when the person acts*, not as it stood when the
  /// issue was found, so an edit made in between is not undone; [write] passes the same record as
  /// its precondition, so one made between this read and the write is not undone either.
  static Future<ZenResult<Object?>> _write<T>(
    ZenResult<T> current,
    Future<ZenResult<Object?>> Function(T current) write,
  ) => switch (current) {
    ZenSuccess(:final data) => write(data),
    ZenFailure(:final error) => Future.value(ZenResult.err(error)),
  };
}
