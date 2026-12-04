// ADR-147: each refusal Prudent Local can give the shared screens is said as the sentence for it.
// The refusals are the real ones, from the real ledger over two real stores, so a rule number a
// sentence is chosen by cannot drift from the ledger's. The store's own text, which is English and
// names a record by its internal id, never reaches a screen.
import 'package:fixnum/fixnum.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' show Icons;
import 'package:prudent_local_store/prudent_local_store.dart';
import 'package:prudent_proto/generated/prudent/v1/accounts.pb.dart' as wire;
import 'package:prudent_proto/generated/prudent/v1/budgets.pb.dart' as wire;
import 'package:prudent_proto/generated/prudent/v1/goal_allocations.pb.dart'
    as wire;
import 'package:prudent_proto/generated/prudent/v1/goals.pb.dart' as wire;
import 'package:prudent_proto/generated/prudent/v1/plans.pb.dart' as wire;
import 'package:prudent_proto/generated/prudent/v1/records.pb.dart' as wire;
import 'package:prudent_ui/account/correction_error.dart';
import 'package:prudent_ui/budget/budget_remove_error.dart';
import 'package:prudent_ui/budget/budget_reset_error.dart';
import 'package:prudent_ui/budget/budget_revoke_error.dart';
import 'package:prudent_ui/budget/budget_save_error.dart';
import 'package:prudent_ui/goal/goal_allocation_error.dart';
import 'package:prudent_ui/goal/goal_change_error.dart';
import 'package:prudent_ui/goal/goal_save_error.dart';
import 'package:prudent_ui/l10n/generated/prudent_localizations.dart';
import 'package:prudent_ui/plan/plan_delete_error.dart';
import 'package:prudent_ui/plan/plan_save_error.dart';
import 'package:prudent_ui/reminder/occurrence_change_error.dart';
import 'package:prudent_ui/reminder/reminder_change_error.dart';
import 'package:zen_core/zen_core.dart';
import 'package:zen_ui_widgets/zen_ui_widgets.dart' show ZenButton;

import 'support/ledger_setup.dart';
import 'support/local_app_harness.dart';
import 'support/two_local_devices.dart';

const _allocate = wire.GoalAllocationKind.GOAL_ALLOCATION_KIND_ALLOCATE;

/// The refusal a ledger call a test expects to fail was given.
ZenError refusal<T>(ZenResult<T> result) => switch (result) {
  ZenFailure(:final error) => error,
  ZenSuccess() => throw StateError('expected a refusal'),
};

Future<wire.Goal> addGoal(Ledger on) async => ok(
  await on.createGoal(
    wire.CreateGoalRequest(
      name: 'Car',
      currency: 'PLN',
      targetAmountMinor: Int64(500000),
    ),
  ),
);

wire.UpdateGoalRequest renamed(String name) =>
    wire.UpdateGoalRequest(name: name, targetAmountMinor: Int64(500000));

Future<ZenResult<wire.GoalAllocation>> move(
  Ledger on,
  String goal,
  int amount, {
  wire.GoalAllocationKind kind = _allocate,
}) => on.createGoalAllocation(
  wire.CreateGoalAllocationRequest(
    kind: kind,
    amountMinor: Int64(amount),
    targetGoalId: kind == _allocate ? goal : null,
    sourceGoalId: kind == _allocate ? null : goal,
  ),
);

/// An account holding PLN 100.00 that funds goals.
Future<String> addSavings(Ledger on) async => ok(
  await on.createAccount(
    wire.CreateAccountRequest(
      name: 'Savings',
      type: wire.AccountType.ACCOUNT_TYPE_CASH,
      isActive: true,
      eligibleForGoals: true,
      balances: [
        wire.CurrencyBalance(currency: 'PLN', amountMinor: Int64(10000)),
      ],
    ),
  ),
).value.id;

wire.CreatePlanRequest rent(Books books) => wire.CreatePlanRequest(
  title: 'Rent',
  amountMinor: Int64(-2000),
  currency: 'PLN',
  accountId: books.account,
  categoryId: books.category,
  recurrence: wire.Recurrence(
    frequency: wire.RecurrenceFrequency.RECURRENCE_FREQUENCY_MONTHLY,
    interval: 1,
    startDate: '2026-11-20',
    timeZone: 'Europe/Warsaw',
  ),
  reminder: wire.Reminder(enabled: true, leadDays: 7),
);

void main() {
  final t = lookupPrudentLocalizations(const Locale('en'));
  final asOf = DateTime.utc(2026, 11, 19, 12);

  // The ledger's own cases are plain tests: their devices are made on the real event loop, which a
  // widget test's setUp does not have.
  group('the ledger', () {
    late TwoLocalDevices devices;
    late Ledger laptop;
    late Ledger phone;

    setUp(() async {
      devices = await TwoLocalDevices.create();
      laptop = devices.laptop.ledger;
      phone = devices.phone.ledger;
    });
    tearDown(() => devices.dispose());

    test('a correction: nothing to correct, then a disputed balance', () async {
      final books = await openBooks(laptop);
      wire.CreateCorrectionRequest correction(int balance) =>
          wire.CreateCorrectionRequest(
            accountId: books.account,
            currency: 'PLN',
            balanceMinor: Int64(balance),
            date: '2026-11-02',
          );
      expect(
        correctionErrorText(
          t,
          refusal(await laptop.createCorrection(correction(10000))),
        ),
        t.correctionsAlreadyBalanced,
      );

      final record = (await addRecord(laptop, books)).id;
      await devices.sync();
      await editAmount(laptop, books, record, -1200);
      await editAmount(phone, books, record, -1500);
      await devices.sync();
      expect(
        correctionErrorText(
          t,
          refusal(await phone.createCorrection(correction(5000))),
        ),
        t.correctionsInConflict,
      );
    });

    test(
      'an envelope entry: too little, a wrong state, above free money',
      () async {
        await addSavings(laptop);
        final goal = (await addGoal(laptop)).id;
        String said(ZenError error, wire.GoalAllocationKind kind) =>
            goalAllocationErrorText(
              t,
              error,
              kind: kind,
              freeMoneyLeavesOut: false,
            );

        expect(
          said(refusal(await move(laptop, goal, 20000)), _allocate),
          t.goalAllocationOverFree,
        );
        const withdraw = wire.GoalAllocationKind.GOAL_ALLOCATION_KIND_WITHDRAW;
        expect(
          said(
            refusal(await move(laptop, goal, 100, kind: withdraw)),
            withdraw,
          ),
          t.goalAllocationTooLittle,
        );
        ok(await laptop.completeGoal(goal));
        expect(
          said(refusal(await move(laptop, goal, 100)), _allocate),
          t.goalAllocationWrongState,
        );
      },
    );

    test('an addition while the free money leaves a dispute out', () async {
      final books = await openBooks(laptop);
      final savings = await addSavings(laptop);
      final goal = (await addGoal(laptop)).id;
      final record = (await addRecord(laptop, (
        account: savings,
        category: books.category,
      ))).id;
      await devices.sync();
      final onSavings = (account: savings, category: books.category);
      await editAmount(laptop, onSavings, record, -1200);
      await editAmount(phone, onSavings, record, -1500);
      await devices.sync();

      final leftOut = ok(await phone.freeMoney()).unsettled.isNotEmpty;
      expect(leftOut, isTrue);
      expect(
        goalAllocationErrorText(
          t,
          refusal(await move(phone, goal, 100)),
          kind: _allocate,
          freeMoneyLeavesOut: leftOut,
        ),
        t.goalAllocationFreeUnsettled,
      );
    });

    test(
      'a goal: money left in it, a state it cannot leave, archived',
      () async {
        await addSavings(laptop);
        final goal = (await addGoal(laptop)).id;
        ok(await move(laptop, goal, 100));
        expect(
          goalChangeErrorText(
            t,
            refusal(await laptop.archiveGoal(goal)),
            archiving: true,
          ),
          t.goalArchiveHoldsMoney,
        );
        expect(
          goalChangeErrorText(
            t,
            refusal(await laptop.reactivateGoal(goal)),
            archiving: false,
          ),
          t.goalChangeRefused,
        );

        final empty = (await addGoal(laptop)).id;
        ok(await laptop.archiveGoal(empty));
        expect(
          goalSaveErrorText(
            t,
            refusal(await laptop.updateGoal(empty, renamed('Bike'))),
          ),
          t.goalSaveChanged,
        );
      },
    );

    test('a goal in conflict, which the store refuses with no code', () async {
      final goal = (await addGoal(laptop)).id;
      await devices.sync();
      ok(await laptop.updateGoal(goal, renamed('Bike')));
      ok(await phone.updateGoal(goal, renamed('Boat')));
      await devices.sync();

      final saving = refusal(await phone.updateGoal(goal, renamed('Van')));
      expect(saving.message, contains(goal), reason: 'what must not be shown');
      expect(goalSaveErrorText(t, saving), t.goalInConflict);
      expect(
        goalChangeErrorText(
          t,
          refusal(await phone.completeGoal(goal)),
          archiving: false,
        ),
        t.goalInConflict,
      );
    });

    test('a budget: an archived category, an empty slot, a reset made twice', () async {
      final books = await openBooks(laptop);
      const month = '2026-11';
      wire.ResetBudgetCarryOverRequest reset(String from) =>
          wire.ResetBudgetCarryOverRequest(
            categoryId: books.category,
            month: from,
            currency: 'PLN',
          );

      expect(
        budgetRemoveErrorText(
          t,
          refusal(await laptop.deleteBudget(books.category, month, 'PLN')),
        ),
        t.budgetRemoveGone,
      );

      ok(await laptop.archiveCategory(books.category));
      expect(
        budgetSaveErrorText(
          t,
          refusal(await laptop.setBudget(books.category, month, 'PLN', 5000)),
        ),
        t.budgetSaveArchived,
      );
      ok(await laptop.restoreCategory(books.category));

      final first = ok(await laptop.resetBudgetCarryOver(reset(month)));
      expect(
        budgetResetErrorText(
          t,
          refusal(await laptop.resetBudgetCarryOver(reset(month))),
        ),
        t.budgetResetAlready,
      );

      ok(await laptop.revokeBudgetReset(first.id));
      expect(
        budgetRevokeErrorText(
          t,
          refusal(await laptop.revokeBudgetReset(first.id)),
        ),
        t.budgetRevokeAlready,
      );
      expect(
        budgetRevokeErrorText(
          t,
          refusal(await laptop.revokeBudgetReset('not-a-reset')),
        ),
        t.budgetRevokeGone,
      );
    });

    test('a reset while the carry-over leaves out a dispute', () async {
      final books = await openBooks(laptop);
      ok(await laptop.setBudget(books.category, '2026-11', 'PLN', 5000));
      final record = (await addRecord(laptop, books)).id;
      await devices.sync();
      await editAmount(laptop, books, record, -1200);
      await editAmount(phone, books, record, -1500);
      await devices.sync();

      expect(
        budgetResetErrorText(
          t,
          refusal(
            await phone.resetBudgetCarryOver(
              wire.ResetBudgetCarryOverRequest(
                categoryId: books.category,
                month: '2026-12',
                currency: 'PLN',
              ),
            ),
          ),
        ),
        t.budgetResetUnsettled,
      );
    });

    test('a planned transaction and its reminder', () async {
      final books = await openBooks(laptop);
      final plans = PlanLedger(devices.laptop.prudent);
      ok(await plans.createPlan(rent(books)));
      final id = ok(await plans.reminders(asOf: asOf))
          .value
          .reminders
          .single
          .occurrence
          .id;

      ok(await laptop.archiveCategory(books.category));
      expect(
        occurrenceChangeErrorText(
          t,
          refusal(
            await plans.confirm(
              id,
              wire.ConfirmOccurrenceRequest(),
              asOf: asOf,
            ),
          ),
          confirming: true,
        ),
        t.occurrenceCategoryArchived,
      );

      ok(await plans.skip(id, asOf: asOf));
      expect(
        occurrenceChangeErrorText(
          t,
          refusal(await plans.skip(id, asOf: asOf)),
          confirming: false,
        ),
        t.occurrenceResolvedOrInConflict,
      );
      expect(
        reminderChangeErrorText(
          t,
          refusal(await plans.markRead(id, asOf: asOf)),
        ),
        t.reminderEnded,
      );
    });

    test('saving or deleting a planned transaction', () async {
      final books = await openBooks(laptop);
      final plans = PlanLedger(devices.laptop.prudent);
      final id = ok(await plans.createPlan(rent(books))).id;

      wire.UpdatePlanRequest replacement({String? account}) {
        final base = rent(books);
        return wire.UpdatePlanRequest(
          title: base.title,
          amountMinor: base.amountMinor,
          currency: base.currency,
          accountId: account ?? base.accountId,
          categoryId: base.categoryId,
          recurrence: base.recurrence,
          reminder: base.reminder,
        );
      }

      expect(
        planSaveErrorText(
          t,
          refusal(await plans.replacePlan(id, replacement(account: 'nope'))),
        ),
        t.planSaveInvalid,
      );

      ok(await laptop.archiveCategory(books.category));
      expect(
        planSaveErrorText(t, refusal(await plans.createPlan(rent(books)))),
        t.planSaveCategoryArchived,
      );

      ok(await plans.deletePlan(id));
      expect(
        planSaveErrorText(
          t,
          refusal(await plans.replacePlan(id, replacement())),
        ),
        t.planGone,
      );
      expect(
        planDeleteErrorText(t, refusal(await plans.deletePlan(id))),
        t.planGone,
      );
    });

    test('a reminder of a plan two devices disagree about', () async {
      final books = await openBooks(laptop);
      final plans = PlanLedger(devices.laptop.prudent);
      final other = PlanLedger(devices.phone.prudent);
      final plan = ok(await plans.createPlan(rent(books))).id;
      final id = ok(await plans.reminders(asOf: asOf))
          .value
          .reminders
          .single
          .occurrence
          .id;
      await devices.sync();

      Future<void> retitle(PlanLedger on, String title) async {
        final base = rent(books);
        ok(
          await on.replacePlan(
            plan,
            wire.UpdatePlanRequest(
              title: title,
              amountMinor: base.amountMinor,
              currency: base.currency,
              accountId: base.accountId,
              categoryId: base.categoryId,
              recurrence: base.recurrence,
              reminder: base.reminder,
            ),
          ),
        );
      }

      await retitle(plans, 'Flat');
      await retitle(other, 'Home');
      await devices.sync();

      expect(
        reminderChangeErrorText(
          t,
          refusal(await other.markRead(id, asOf: asOf)),
        ),
        t.reminderInConflict,
      );
      expect(
        occurrenceChangeErrorText(
          t,
          refusal(await other.skip(id, asOf: asOf)),
          confirming: false,
        ),
        t.occurrenceInConflict,
      );
    });
  });

  for (final language in ['en', 'uk', 'pl']) {
    testWidgets(
      'the app says a goal in conflict without its record id ($language)',
      (tester) async {
        final words = lookupPrudentLocalizations(Locale(language));
        final own = await twoDevices(tester);
        late String goal;
        late String shown;
        await tester.runAsync(() async {
          goal = (await addGoal(own.laptop.ledger)).id;
          await own.sync();
          ok(await own.laptop.ledger.updateGoal(goal, renamed('Bike')));
          ok(await own.phone.ledger.updateGoal(goal, renamed('Boat')));
          await own.sync();
          // Read here: a ledger call needs the real event loop.
          shown = ok(await own.phone.ledger.getGoal(goal)).name;
        });
        final app = await LocalAppHarness.pump(
          tester,
          own.phone,
          locale: Locale(language),
        );
        await app.openTab(words.goalsTitle);
        await app.tapText(shown);
        await app.tapFinder(find.byIcon(Icons.more_vert));
        await app.tapText(words.goalActionEdit);
        // The press reaches the store, so its handler has to start on the real event loop.
        await app.tapReal(
          find.byWidgetPredicate(
            (widget) => widget is ZenButton && widget.label == words.goalSave,
          ),
        );

        expect(find.text(words.goalInConflict), findsOneWidget);
        expect(find.textContaining(goal), findsNothing);
      },
    );
  }
}
