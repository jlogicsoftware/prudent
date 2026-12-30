import 'package:fixnum/fixnum.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:zen_core/zen_core.dart';

import 'package:prudent_proto/generated/prudent/v1/budgets.pb.dart';
import '../drop_read.dart';
import '../providers.dart';

/// The four things a person can do to a budget: set one, remove one, reset a category's
/// carry-over and take a reset back (ADR-043, ADR-046).
///
/// Each throws the repository's `ZenError` on a refusal, so a screen can say why in a sentence of its
/// own (`budgetSaveErrorText` and its siblings), and each drops what is read from budgets whether it
/// succeeded or not. A success changes more than the slot written — the carry-over into every later
/// month is a sum over it (ADR-045) — and a refusal can mean the figures on screen are older than
/// the store (ADR-147), so in both cases the next read is a fresh one. Reading the summary again
/// is the only way to show the new figure, since nothing about a budget is stored apart from its
/// amount.
class BudgetActions {
  BudgetActions(this._ref);

  final Ref _ref;

  /// Sets the amount for one category, [month] (`YYYY-MM`) and [currency], creating the budget or
  /// replacing its amount.
  Future<void> set({
    required String categoryId,
    required String month,
    required String currency,
    required Int64 amountMinor,
  }) => _drop(
    () => _ref
        .read(prudentRepositoryProvider)
        .setBudget(
          categoryId: categoryId,
          month: month,
          currency: currency,
          request: SetBudgetRequest(amountMinor: amountMinor),
        ),
  );

  /// Removes the budget for one category, [month] and [currency].
  Future<void> remove({
    required String categoryId,
    required String month,
    required String currency,
  }) => _drop(
    () => _ref
        .read(prudentRepositoryProvider)
        .deleteBudget(categoryId: categoryId, month: month, currency: currency),
  );

  /// Resets one category's carry-over in [currency] from [month] onward. An empty [note] is none.
  Future<void> resetCarryOver({
    required String categoryId,
    required String month,
    required String currency,
    required String note,
  }) => _drop(
    () => _ref
        .read(prudentRepositoryProvider)
        .resetBudgetCarryOver(
          ResetBudgetCarryOverRequest(
            categoryId: categoryId,
            month: month,
            currency: currency,
            note: note.isEmpty ? null : note,
          ),
        ),
  );

  /// Takes the reset [id] back. The entry stays in the history, marked revoked.
  Future<void> revokeReset(String id) =>
      _drop(() => _ref.read(prudentRepositoryProvider).revokeBudgetCarryOverReset(id));

  Future<void> _drop<T>(Future<ZenResult<T>> Function() write) async {
    try {
      final result = await write();
      result.fold((_) => null, (error) => throw error);
    } finally {
      _ref.dropRead(budgetSummaryProvider);
      _ref.dropRead(budgetsProvider);
      _ref.dropRead(budgetResetsProvider);
    }
  }
}

final budgetActionsProvider = Provider<BudgetActions>(
  BudgetActions.new,
  dependencies: [prudentRepositoryProvider],
);
