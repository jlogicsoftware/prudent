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
import 'category_kind_check.dart';

/// The actions the store-model checks offer, each one ordinary write through [PrudentLocalStore]'s
/// rules — so a repair can be refused like any other write, and is then shown, never retried.
///
/// A repair acts on the record as it stands when the store runs it, but only while the issue it was
/// offered for is still the one that holds: a delete, a move or a clear is given the break it
/// answers as a `stillBroken` test and run in the write's own turn, so a sync that delivered another
/// device's settlement meanwhile refuses it ([issueGone], ADR-149). One that removes a record of a
/// group and keeps the others also requires one of the others to be there still ([anotherOfGroup]).
/// A repair that writes a value carries what it was built from as its precondition (ADR-115): an
/// edit from the record as it was read when the person acted, a re-creation from "still deleted" —
/// so a sync arriving in between is never written over (a record another device restored is not
/// reset to the defaults here).
///
/// A repair that points a record or plan at an account or category the person chose also rechecks
/// the choice in the write's turn ([targetAccount], [targetCategory], ADR-153): the candidates were
/// built when the prompt opened, and the one picked may have been deleted, archived or deactivated
/// since — a record moved onto it would be broken again the moment it was written.
abstract final class Repairs {
  static IntegrityAction deleteRecord(
    PrudentLocalStore store,
    String id, {
    required bool Function(Record current) stillBroken,
  }) => IntegrityAction.now(
    'delete_record',
    () => store.deleteRecord(id, expect: whileBroken(stillBroken)),
  );

  static IntegrityAction deleteTransfer(
    PrudentLocalStore store,
    String id, {
    required bool Function(Transfer current) stillBroken,
  }) => IntegrityAction.now(
    'delete_transfer',
    () => store.deleteTransfer(id, expect: whileBroken(stillBroken)),
  );

  static IntegrityAction deletePlan(
    PrudentLocalStore store,
    String id, {
    required bool Function(Plan current) stillBroken,
  }) => IntegrityAction.now(
    'delete_plan',
    () => store.deletePlan(id, expect: whileBroken(stillBroken)),
  );

  static IntegrityAction deleteBudget(
    PrudentLocalStore store,
    String id, {
    required bool Function(Budget current) stillBroken,
  }) => IntegrityAction.now(
    'delete_budget',
    () => store.deleteBudget(id, expect: whileBroken(stillBroken)),
  );

  static IntegrityAction deleteAccountCurrency(
    PrudentLocalStore store,
    String id, {
    required bool Function(AccountCurrency current) stillBroken,
  }) => IntegrityAction.now(
    'delete_account_currency',
    () => store.deleteAccountCurrency(id, expect: whileBroken(stillBroken)),
  );

  /// The refusal of a repair whose issue is no longer the one it was offered for: another device
  /// settled it, or changed the record, since it was shown. Nothing was written.
  static const ZenError issueGone = IntegrityRefusals.issueGoneError;

  /// The precondition of a repair that is right only while [stillBroken] holds of the record it acts
  /// on: it runs inside the write's turn, so it sees what a sync delivered while the write waited,
  /// and reads whatever else the break depends on ([absent], [held]) from the store then. A record
  /// that is gone is the store's own answer, given before this runs.
  static WriteExpect<T> whileBroken<T extends GeneratedMessage>(
    bool Function(T current) stillBroken,
  ) =>
      (current) => current != null && stillBroken(current) ? null : issueGone;

  /// [first], then [second]: the first refusal wins, so a repair says "settled elsewhere" before it
  /// says "changed".
  static WriteExpect<T> both<T extends GeneratedMessage>(
    WriteExpect<T> first,
    WriteExpect<T> second,
  ) =>
      (current) => first(current) ?? second(current);

  /// The precondition's last part for a repair that moves a record or plan to the account
  /// [accountId]: the account must still be there (the ledger's own rule, 5.17) and active (the
  /// offer's: [activeAccounts] lists only those), so the write keeps the choice to what was offered.
  /// It runs inside the write's turn, after [whileBroken] and the record's own `asRead`, so a
  /// repair is first "settled elsewhere", then "changed", and only then "the choice is gone". A
  /// target that cannot be read is refused with its own error rather than guessed at.
  static ZenError? targetAccount(PrudentLocalStore store, String accountId) =>
      switch (store.accounts.get(accountId)) {
        ZenSuccess(:final data) => data.active ? null : IntegrityRefusals.targetGoneError,
        ZenFailure(error: ZenNotFoundError()) => IntegrityRefusals.targetGoneError,
        ZenFailure(:final error) => error,
      };

  /// The same for a repair that files a record or plan under the category [categoryId], whose
  /// posting is [amountMinor]: the category must still be there, not archived and still accept the
  /// amount's direction (`CategoryKindCheck.canFile`) — what `Ledger` requires of a record or plan
  /// filed under a new category (rules 5.19, 5.20, 6.29).
  static ZenError? targetCategory(PrudentLocalStore store, String categoryId, int amountMinor) =>
      switch (store.categories.get(categoryId)) {
        ZenSuccess(:final data) =>
          !data.archived && CategoryKindCheck.canFile(data.kind, amountMinor)
              ? null
              : IntegrityRefusals.targetGoneError,
        ZenFailure(error: ZenNotFoundError()) => IntegrityRefusals.targetGoneError,
        ZenFailure(:final error) => error,
      };

  /// Whether the record [id] of [collection] is not there: never written or deleted. A record that
  /// cannot be read is not absent, so a repair that needs it gone is refused rather than guessing.
  static bool absent<T extends GeneratedMessage>(ZenCollection<T> collection, String id) =>
      collection.get(id).errorOrNull is ZenNotFoundError;

  /// Whether [accountId] holds [currency] now (an account-currency record for the pair).
  static bool held(PrudentLocalStore store, String accountId, String currency) => switch (store
      .accountCurrencies
      .list()) {
    ZenSuccess(:final data) => data.any((c) => c.accountId == accountId && c.currency == currency),
    ZenFailure() => true,
  };

  /// Whether anything in the store still names the account [id]: a record's or plan's posting, a
  /// transfer's side or an account-currency. A collection that cannot be read counts as naming it,
  /// so a re-creation is not refused on a guess.
  static bool accountNamed(PrudentLocalStore store, String id) =>
      _anyNames(store.records.list(), (Record r) => r.posting.accountId == id) ||
      _anyNames(
        store.transfers.list(),
        (Transfer t) => t.source.accountId == id || t.destination.accountId == id,
      ) ||
      _anyNames(store.plans.list(), (Plan p) => p.posting.accountId == id) ||
      _anyNames(store.accountCurrencies.list(), (AccountCurrency c) => c.accountId == id);

  /// Whether anything still names the category [id]: a record, a plan, a budget or a reset.
  static bool categoryNamed(PrudentLocalStore store, String id) =>
      _anyNames(store.records.list(), (Record r) => r.hasCategoryId() && r.categoryId == id) ||
      _anyNames(store.plans.list(), (Plan p) => p.categoryId == id) ||
      _anyNames(store.budgets.list(), (Budget b) => b.categoryId == id) ||
      _anyNames(store.budgetResets.list(), (BudgetCarryOverReset r) => r.categoryId == id);

  static bool _anyNames<T>(ZenResult<Iterable<T>> result, bool Function(T) names) =>
      switch (result) {
        ZenSuccess(:final data) => data.any(names),
        ZenFailure() => true,
      };

  /// Re-creates a deleted account under its old id, with the name the person gives. The store keeps
  /// no content of a deleted record (a tombstone), so only the name can be asked for; the rest takes
  /// the defaults of a new account and can be edited afterwards.
  static IntegrityAction recreateAccount(PrudentLocalStore store, String id) =>
      IntegrityAction.withText(
        'recreate_account',
        (name) => store.putAccount(
          store.madeHere(
            Account(
              id: id,
              name: name.trim(),
              active: true,
              includeInTotal: true,
              includeInOverview: true,
            ),
          ),
          // Only while something still names it: another device may have deleted what did, and an
          // account nothing needs would be one more to look after.
          expect: (current) => accountNamed(store, id)
              ? WriteExpects.asRead<Account>(null, changed: () => issueGone)(current)
              : issueGone,
        ),
      );

  /// Re-creates a deleted category under its old id, with the title the person gives.
  static IntegrityAction recreateCategory(PrudentLocalStore store, String id) =>
      IntegrityAction.withText(
        'recreate_category',
        (title) => store.putCategory(
          store.madeHere(Category(id: id, title: title.trim())),
          expect: (current) => categoryNamed(store, id)
              ? WriteExpects.asRead<Category>(null, changed: () => issueGone)(current)
              : issueGone,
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
        store.madeHere(
          AccountCurrency(
            id: DerivedIds.accountCurrency(accountId, currency),
            accountId: accountId,
            currency: currency,
            openingMinor: Int64.ZERO,
            position: position,
          ),
        ),
        // Another device may have added the currency meanwhile, with an opening of its own, or
        // deleted the account: giving a currency to an account that is not there breaks it again.
        expect: (current) => store.accounts.get(accountId).isSuccess
            ? WriteExpects.asRead<AccountCurrency>(null, changed: () => issueGone)(current)
            : issueGone,
      ),
    );
  }

  /// Moves the record to one of [accountIds], keeping its currency and amount (one posting, so the
  /// three change together). Null when there is nowhere to move it.
  static IntegrityAction? moveRecordToAccount(
    PrudentLocalStore store,
    Record record,
    Iterable<String> accountIds, {
    required bool Function(Record current) stillBroken,
  }) {
    final choices = accountIds.where((id) => id != record.posting.accountId).toList()..sort();
    if (choices.isEmpty) return null;
    return IntegrityAction.choose(
      'move_to_account',
      choices,
      (accountId) => _write(
        store.records.get(record.id),
        (current) => store.putRecord(
          current.deepCopy()..posting = (current.posting.deepCopy()..accountId = accountId),
          expect: both(
            both(whileBroken(stillBroken), WriteExpects.asRead(current)),
            (_) => targetAccount(store, accountId),
          ),
        ),
      ),
    );
  }

  /// Files the record under one of [categoryIds]. Null when there is no other category.
  static IntegrityAction? moveRecordToCategory(
    PrudentLocalStore store,
    Record record,
    Iterable<String> categoryIds, {
    required bool Function(Record current) stillBroken,
  }) {
    final choices = categoryIds.where((id) => id != record.categoryId).toList()..sort();
    if (choices.isEmpty) return null;
    return IntegrityAction.choose(
      'move_to_category',
      choices,
      (categoryId) => _write(
        store.records.get(record.id),
        (current) => store.putRecord(
          current.deepCopy()..categoryId = categoryId,
          expect: both(
            both(whileBroken(stillBroken), WriteExpects.asRead(current)),
            (_) => targetCategory(store, categoryId, current.posting.amountMinor.toInt()),
          ),
        ),
      ),
    );
  }

  static IntegrityAction? movePlanToAccount(
    PrudentLocalStore store,
    Plan plan,
    Iterable<String> accountIds, {
    required bool Function(Plan current) stillBroken,
  }) {
    final choices = accountIds.where((id) => id != plan.posting.accountId).toList()..sort();
    if (choices.isEmpty) return null;
    return IntegrityAction.choose(
      'move_to_account',
      choices,
      (accountId) => _write(
        store.plans.get(plan.id),
        (current) => store.putPlan(
          current.deepCopy()..posting = (current.posting.deepCopy()..accountId = accountId),
          expect: both(
            both(whileBroken(stillBroken), WriteExpects.asRead(current)),
            (_) => targetAccount(store, accountId),
          ),
        ),
      ),
    );
  }

  static IntegrityAction? movePlanToCategory(
    PrudentLocalStore store,
    Plan plan,
    Iterable<String> categoryIds, {
    required bool Function(Plan current) stillBroken,
  }) {
    final choices = categoryIds.where((id) => id != plan.categoryId).toList()..sort();
    if (choices.isEmpty) return null;
    return IntegrityAction.choose(
      'move_to_category',
      choices,
      (categoryId) => _write(
        store.plans.get(plan.id),
        (current) => store.putPlan(
          current.deepCopy()..categoryId = categoryId,
          expect: both(
            both(whileBroken(stillBroken), WriteExpects.asRead(current)),
            (_) => targetCategory(store, categoryId, current.posting.amountMinor.toInt()),
          ),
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
