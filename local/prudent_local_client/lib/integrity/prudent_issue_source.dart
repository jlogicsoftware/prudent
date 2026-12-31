import 'package:fixnum/fixnum.dart';
import 'package:flutter/foundation.dart';
import 'package:prudent_local_store/prudent_local_store.dart';
import 'package:prudent_ui/money.dart';
import 'package:zen_core/zen_core.dart';
import 'package:zen_ui_store/zen_ui_store.dart';

import '../l10n/generated/local_localizations.dart';

/// The integrity runner's issues (ADR-102 D6, ADR-111) as `zen_ui_store` application issues, beside
/// the store's own conflicts (jZenDev/jZen#233): the banner counts them and the conflict list shows
/// them with Prudent's actions. Nothing is fixed silently (ADR-100 T23).
///
/// [IntegrityIssue] is data; this gives it words in the person's language, chosen by its code, and
/// names records by what the person calls them. What an action needs from the person, a choice among
/// records or a name, is asked by `ZenIssueScreen` itself (jZenDev/jZen#256); cancelling there runs
/// nothing and leaves the issue.
ZenIssueSource prudentIssueSource(
  IntegrityRunner runner,
  LocalLocalizations t,
) => ZenIssueSource(
  issues: () => switch (runner.evaluate()) {
    ZenSuccess(:final data) => [
      for (final issue in data) _issue(issue, runner.store, t),
    ],
    // A store that cannot be read is never reported as "no issues": it is one issue that says so.
    ZenFailure(:final error) => [
      ZenIssue(
        id: 'store.unreadable',
        title: t.issueUnknown(error.runtimeType.toString()),
        description: t.issueUnknownBody,
        actions: [
          // "Try again" writes nothing: `ZenIssueScreen` closes on success and the banner and the list
          // call [issues] again, which reads the store afresh. That re-evaluation is the retry, and the
          // issue stays for as long as the store still cannot be read. `unreadable_store_issue_test.dart`
          // pins both (jlogicsoftware/prudent#278).
          ZenIssueAction(
            label: t.startFailedRetry,
            run: () async => const ZenResult.ok(null),
          ),
        ],
      ),
    ],
  },
  changes: runner.changes,
);

ZenIssue _issue(
  IntegrityIssue issue,
  PrudentLocalStore store,
  LocalLocalizations t,
) {
  final names = _sampleNames(issue, store, t);
  final (title, description) = _words(issue, names, t);
  // Said for every copy whose amount differs, also one the names leave out.
  final note = issue.facts.containsKey('amounts_differ')
      ? '\n\n${t.movedCopyAmountsNote}'
      : '';
  return ZenIssue(
    id: issue.id,
    title: title,
    description: '$description$note',
    actions: [
      for (final action in issue.actions)
        _action(action, names, note, store, t),
    ],
  );
}

ZenIssueAction _action(
  IntegrityAction action,
  String names,
  String note,
  PrudentLocalStore store,
  LocalLocalizations t,
) {
  Future<ZenResult<Object?>> run([String? input]) async =>
      _worded(await action.run(input), t);
  final choices = action.choices;
  if (choices != null) {
    return ZenIssueAction.choose(
      label: _label(action.code, t),
      choices: action.code == 'delete_one_record'
          ? _postedChoices(store, choices, t)
          : [for (final id in choices) (id, _nameOf(store, id, t))],
      run: run,
    );
  }
  if (action.needsText) {
    return ZenIssueAction.text(
      label: _label(action.code, t),
      fieldLabel: t.recreateNameField,
      run: run,
    );
  }
  return ZenIssueAction(
    label: _label(action.code, t),
    run: run,
    confirmation: repairConfirmation(action.code, t, names: names, note: note),
  );
}

/// What is asked before a repair the person cannot take back (jZenDev/jZen#350): each of these
/// removes something. The other plain repairs only add or switch something that can be changed
/// again, and run when pressed. A repair that asks for a choice or a text has a step of its own.
/// [names] is what a repair of several items removes, as the issue names them, and [note] what the
/// issue adds about them.
@visibleForTesting
ZenIssueConfirmation? repairConfirmation(
  String code,
  LocalLocalizations t, {
  String names = '',
  String note = '',
}) {
  ZenIssueConfirmation delete(String title, String message) =>
      ZenIssueConfirmation(
        title: title,
        message: message,
        confirmLabel: t.confirmDeleteButton,
      );
  return switch (code) {
    'delete_record' => delete(
      t.confirmDeleteRecordTitle,
      t.confirmDeleteRecordBody,
    ),
    'delete_transfer' => delete(
      t.confirmDeleteTransferTitle,
      t.confirmDeleteTransferBody,
    ),
    'delete_plan' => delete(t.confirmDeletePlanTitle, t.confirmDeletePlanBody),
    'delete_budget' => delete(
      t.confirmDeleteBudgetTitle,
      t.confirmDeleteBudgetBody,
    ),
    'delete_account_currency' => delete(
      t.confirmDeleteCurrencyTitle,
      t.confirmDeleteCurrencyBody,
    ),
    'remove_moved_rows' => delete(
      t.confirmRemoveMovedRowsTitle,
      _oneStop(t.confirmRemoveMovedRowsBody(names)),
    ),
    'remove_moved_copies' => delete(
      t.confirmRemoveMovedCopiesTitle,
      '${_oneStop(t.confirmRemoveMovedCopiesBody(names))}$note',
    ),
    'forget_account_number' => ZenIssueConfirmation(
      title: t.confirmForgetNumberTitle,
      message: t.confirmForgetNumberBody,
      confirmLabel: t.confirmForgetNumberButton,
    ),
    _ => null,
  };
}

/// A refusal a repair makes on its own account ([IntegrityRefusals]) in the person's language:
/// `ZenIssueScreen` shows the error's message. Every other result is passed on as it is.
ZenResult<Object?> _worded(ZenResult<Object?> result, LocalLocalizations t) {
  if (result case ZenFailure(:final error)) {
    final words = switch (error.internalData?['code']) {
      IntegrityRefusals.groupGone => t.repairGroupGone,
      IntegrityRefusals.issueGone => t.repairIssueGone,
      IntegrityRefusals.targetGone => t.repairTargetGone,
      IntegrityRefusals.unsettled => t.repairUnsettled,
      IntegrityRefusals.entriesMissing => t.repairEntriesMissing,
      IntegrityRefusals.paymentUnsettled => t.repairPaymentUnsettled,
      IntegrityRefusals.stillUsed => t.repairStillUsed,
      _ => null,
    };
    if (words != null) {
      return ZenResult.err(
        ZenConflictError(words, internalData: error.internalData),
      );
    }
  }
  return result;
}

/// What the person calls the record [id]: an account's or category's name, a record's title and
/// date, a carry-over reset's month — and, where two choices would otherwise read alike, what
/// differs between them. Never an account number (ADR-100 T22).
///
/// Two balance corrections made in the app on one date share the title "Balance correction" and the
/// date, and two resets of one slot share its month and currency (jlogicsoftware/prudent#320), so a
/// correction also says the balance it asked for and the change it made, and a reset the carry-over
/// it discarded, when, and whether this device made it. A correction has no author in the store, so
/// none is said; a device has no name, so a reset says only "this device" or "another".
String _nameOf(PrudentLocalStore store, String id, LocalLocalizations t) {
  if (store.accounts.get(id).dataOrNull case final a?) return a.name;
  if (store.categories.get(id).dataOrNull case final c?) return c.title;
  if (store.records.get(id).dataOrNull case final r?) {
    if (!r.hasCorrection()) return '${r.title}, ${r.date}';
    final amount = r.posting.amountMinor;
    return t.choiceCorrection(
      r.title,
      r.date,
      // A balance of zero is stored as an unset target, and reads as zero here.
      '${formatMinorUnits(r.correction.targetMinor)} ${r.posting.currency}',
      '${amount > Int64.ZERO ? '+' : ''}${formatMinorUnits(amount)}',
    );
  }
  if (store.budgetResets.get(id).dataOrNull case final reset?) {
    return t.choiceReset(
      reset.month,
      reset.currency,
      '${formatMinorUnits(reset.discardedMinor)} ${reset.currency}',
      _stamp(reset.createdAtMs),
      reset.createdBy == store.deviceId
          ? t.choiceMadeHere
          : t.choiceMadeElsewhere,
    );
  }
  if (store.transfers.get(id).dataOrNull case final transfer?) {
    return '${transfer.title}, ${transfer.date}';
  }
  if (store.plans.get(id).dataOrNull case final plan?) return plan.title;
  if (store.budgets.get(id).dataOrNull case final budget?) {
    final category = _nameOf(store, budget.categoryId, t);
    return '$category, ${budget.month}, ${budget.currency}';
  }
  if (store.accountCurrencies.get(id).dataOrNull case final held?) {
    return '${_nameOf(store, held.accountId, t)}, ${held.currency}';
  }
  if (store.occurrences.get(id).dataOrNull case final occurrence?) {
    final plan = _nameOf(store, occurrence.planId, t);
    return '$plan, ${occurrence.occurrenceDate}';
  }
  return id;
}

/// The forms of one imported record, which share a title and a date, told apart by amount and
/// account: `Bread, 2026-11-02, -10.00 PLN, Cash`. Forms that still read alike also say their
/// category, payee and note, so the person sees what goes with the one they delete.
List<(String, String)> _postedChoices(
  PrudentLocalStore store,
  List<String> ids,
  LocalLocalizations t,
) {
  String name(String id, {bool full = false}) {
    final record = store.records.get(id).dataOrNull;
    if (record == null) return _nameOf(store, id, t);
    final Posting(:amountMinor, :currency, :accountId) = record.posting;
    return [
      _nameOf(store, id, t),
      '${formatMinorUnits(amountMinor)} $currency',
      // An account deleted from under it has no name, and its id would tell the person nothing.
      ?store.accounts.get(accountId).dataOrNull?.name,
      if (full) ...[
        ?store.categories.get(record.categoryId).dataOrNull?.title,
        if (record.payee.isNotEmpty) record.payee,
        if (record.note.isNotEmpty) record.note,
      ],
    ].join(', ');
  }

  final names = [for (final id in ids) name(id)];
  return [
    for (final (i, id) in ids.indexed)
      (
        id,
        names.where((n) => n == names[i]).length > 1
            ? name(id, full: true)
            : names[i],
      ),
  ];
}

/// The items an issue about several of them names, `Rent, 2026-10-01; Old`: the store samples the
/// first few, and "…" says there are more. Empty for an issue that samples none. A second copy whose
/// amount is not that of the newer record (`twins`) is named with both.
String _sampleNames(
  IntegrityIssue issue,
  PrudentLocalStore store,
  LocalLocalizations t,
) {
  final sample = issue.facts['sample'];
  if (sample == null) return '';
  final ids = sample.split(',');
  final twins = issue.facts['twins']?.split(',');
  final more = ids.length < int.parse(issue.facts['count'] ?? '0');
  return [
    for (final (i, id) in ids.indexed) _copyName(store, id, twins?[i], t),
    if (more) '…',
  ].join('; ');
}

String _copyName(
  PrudentLocalStore store,
  String id,
  String? twin,
  LocalLocalizations t,
) {
  final name = _nameOf(store, id, t);
  final older = store.records.get(id).dataOrNull?.posting;
  final newer = twin == null
      ? null
      : store.records.get(twin).dataOrNull?.posting;
  if (older == null || newer == null) return name;
  String amount(Posting p) =>
      '${formatMinorUnits(p.amountMinor)} ${p.currency}';
  return amount(older) == amount(newer)
      ? name
      : t.movedCopyAmounts(name, amount(older), amount(newer));
}

/// [text] without the full stop that follows the "…" of a cut list of names ([_sampleNames]): the
/// sentences end the list with one, which is right only when the list is whole.
String _oneStop(String text) => text.replaceFirst('; ….', '; …');

/// A moment as the person's own clock reads it, `2026-11-05 14:30`: the dates beside it are ISO too.
String _stamp(Int64 epochMs) {
  final at = DateTime.fromMillisecondsSinceEpoch(epochMs.toInt());
  String two(int n) => n.toString().padLeft(2, '0');
  return '${at.year}-${two(at.month)}-${two(at.day)} ${two(at.hour)}:${two(at.minute)}';
}

String _label(String code, LocalLocalizations t) => switch (code) {
  'delete_record' => t.actionDeleteRecord,
  'delete_transfer' => t.actionDeleteTransfer,
  'delete_plan' => t.actionDeletePlan,
  'delete_budget' => t.actionDeleteBudget,
  'delete_account_currency' => t.actionDeleteAccountCurrency,
  'recreate_account' => t.actionRecreateAccount,
  'recreate_category' => t.actionRecreateCategory,
  'add_currency' => t.actionAddCurrency,
  'category_takes_both' => t.actionCategoryTakesBoth,
  'clear_default_account' => t.actionClearDefaultAccount,
  'allocate_deficit' => t.actionAllocateDeficit,
  'clear_skip' => t.actionClearSkip,
  'undo_overshoot' => t.actionUndoOvershoot,
  'check_again' => t.actionCheckAgain,
  'reactivate_goal' => t.actionReactivateGoal,
  'withdraw_all' => t.actionWithdrawAll,
  'move_to_account' => t.actionMoveToAnotherAccount,
  'move_to_category' => t.actionMoveToAnotherCategory,
  'choose_default_account' => t.actionChooseAnotherDefault,
  'delete_correction' => t.actionDeleteOneCorrection,
  'delete_one_record' => t.actionDeleteOneRecord,
  'correct_to_target' => t.actionKeepOneCorrection,
  'clear_account_number' => t.actionClearOneAccountNumber,
  'restore_account_number' => t.actionRestoreAccountNumber,
  'forget_account_number' => t.actionForgetAccountNumber,
  'revoke_reset' => t.actionRevokeOneReset,
  'remove_moved_rows' => t.actionRemoveMovedRows,
  'remove_moved_copies' => t.actionRemoveMovedCopies,
  'keep_moved_rows' => t.actionKeepMovedRows,
  _ => t.actionUnknown(code, ''),
};

/// The title and the description of an issue, by its code. A code this build has no words for (a
/// check a later unit adds) is still shown, named by its code, with its actions.
(String, String) _words(
  IntegrityIssue issue,
  String names,
  LocalLocalizations t,
) => switch (issue.code) {
  'reference.record_account_missing' => (
    t.issueRecordAccountMissing,
    t.issueRecordAccountMissingBody,
  ),
  'reference.record_category_missing' => (
    t.issueRecordCategoryMissing,
    t.issueRecordCategoryMissingBody,
  ),
  'reference.transfer_account_missing' => (
    t.issueTransferAccountMissing,
    t.issueTransferAccountMissingBody,
  ),
  'reference.currency_account_missing' => (
    t.issueCurrencyAccountMissing,
    t.issueCurrencyAccountMissingBody,
  ),
  'reference.plan_account_missing' => (
    t.issuePlanAccountMissing,
    t.issuePlanAccountMissingBody,
  ),
  'reference.plan_category_missing' => (
    t.issuePlanCategoryMissing,
    t.issuePlanCategoryMissingBody,
  ),
  'reference.budget_category_missing' => (
    t.issueBudgetCategoryMissing,
    t.issueBudgetCategoryMissingBody,
  ),
  'reference.reset_category_missing' => (
    t.issueResetCategoryMissing,
    t.issueResetCategoryMissingBody,
  ),
  'reference.default_account_missing' => (
    t.issueDefaultAccountMissing,
    t.issueDefaultAccountMissingBody,
  ),
  'currency.record_not_held' => (
    t.issueRecordNotHeld,
    t.issueRecordNotHeldBody,
  ),
  'currency.transfer_not_held' => (
    t.issueTransferNotHeld,
    t.issueTransferNotHeldBody,
  ),
  'currency.plan_not_held' => (t.issuePlanNotHeld, t.issuePlanNotHeldBody),
  'category.kind_refuses_sign' => (
    t.issueCategoryKind,
    t.issueCategoryKindBody,
  ),
  'account.number_duplicate' => (
    t.issueAccountNumberDuplicate,
    t.issueAccountNumberDuplicateBody,
  ),
  'account.number_lost' => (
    t.issueAccountNumberLost,
    t.issueAccountNumberLostBody,
  ),
  'budget.reset_slot_twice' => (
    t.issueResetSlotTwice,
    t.issueResetSlotTwiceBody,
  ),
  'record.moved_and_kept' => (
    t.issueRecordMovedAndKept,
    t.issueRecordMovedAndKeptBody,
  ),
  'correction.made_apart' => (
    t.issueCorrectionsMadeApart,
    t.issueCorrectionsMadeApartBody,
  ),
  'goal.envelope_below_zero' => (
    t.issueEnvelopeBelowZero,
    t.issueEnvelopeBelowZeroBody,
  ),
  'goal.archived_holds_money' => (
    t.issueArchivedGoalHoldsMoney,
    t.issueArchivedGoalHoldsMoneyBody,
  ),
  'occurrence.skipped_and_paid' => (
    t.issueSkippedAndPaid,
    t.issueSkippedAndPaidBody,
  ),
  'goal.repairs_made_apart' => (
    t.issueRepairsMadeApart,
    t.issueRepairsMadeApartBody,
  ),
  'goal.entries_missing' => (
    t.issueGoalEntriesMissing,
    t.issueGoalEntriesMissingBody,
  ),
  'move_in.rows_gone' => (
    t.issueMovedRowsGone,
    _oneStop(t.issueMovedRowsGoneBody(issue.facts['count'] ?? '', names)),
  ),
  'move_in.rows_twice' => (
    t.issueMovedRowsTwice,
    _oneStop(t.issueMovedRowsTwiceBody(issue.facts['count'] ?? '', names)),
  ),
  _ => (t.issueUnknown(issue.code), t.issueUnknownBody),
};

/// Every issue code this build has words for; a test holds it to the checks the runner has.
const Set<String> wordedIssueCodes = {
  'reference.record_account_missing',
  'reference.record_category_missing',
  'reference.transfer_account_missing',
  'reference.currency_account_missing',
  'reference.plan_account_missing',
  'reference.plan_category_missing',
  'reference.budget_category_missing',
  'reference.reset_category_missing',
  'reference.default_account_missing',
  'currency.record_not_held',
  'currency.transfer_not_held',
  'currency.plan_not_held',
  'category.kind_refuses_sign',
  'account.number_duplicate',
  'account.number_lost',
  'budget.reset_slot_twice',
  'record.moved_and_kept',
  'correction.made_apart',
  'goal.envelope_below_zero',
  'goal.archived_holds_money',
  'occurrence.skipped_and_paid',
  'goal.repairs_made_apart',
  'goal.entries_missing',
  'move_in.rows_gone',
  'move_in.rows_twice',
};
