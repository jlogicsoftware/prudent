import 'dart:io';

import 'package:prudent_local_core/parity.dart';
import 'package:prudent_local_core/prudent_local_core.dart';
import 'package:prudent_proto/generated/prudent/v1/accounts.pb.dart' as wire;
import 'package:prudent_proto/generated/prudent/v1/budgets.pb.dart' as wire;
import 'package:prudent_proto/generated/prudent/v1/categories.pb.dart' as wire;
import 'package:prudent_proto/generated/prudent/v1/goal_allocations.pb.dart' as wire;
import 'package:prudent_proto/generated/prudent/v1/goals.pb.dart' as wire;
import 'package:prudent_proto/generated/prudent/v1/imports.pb.dart' as wire;
import 'package:prudent_proto/generated/prudent/v1/plans.pb.dart' as wire;
import 'package:prudent_proto/generated/prudent/v1/privacy.pb.dart' as wire;
import 'package:prudent_proto/generated/prudent/v1/records.pb.dart' as wire;
import 'package:prudent_proto/generated/prudent/v1/settings.pb.dart' as wire;
import 'package:protobuf/protobuf.dart';
import 'package:zen_core/zen_core.dart';
import 'package:zen_store/zen_store.dart';

import '../imports/import_workflow.dart';
import '../analytics/analytics.dart';
import '../ledger/ledger.dart';
import '../ledger/ledger_errors.dart';
import '../ledger/ledger_view.dart';
import '../ledger/plan_ledger.dart';
import '../ledger/record_query.dart';
import '../integrity/integrity_issue.dart';
import '../integrity/integrity_runner.dart';
import '../move_in/move_in.dart';
import '../prudent_local_store.dart';
import 'import_parity.dart';

/// The local side of the parity suite (ADR-107, ADR-113): every parity operation answered by the
/// [Ledger] over a real encrypted [ZenStore] in a temporary directory, one fresh store per scenario.
///
/// It replaced unit 3's in-memory `LocalRulesBackend` under the same operation names, as ADR-107
/// planned: the scenarios and the engine did not change. Answers are wire messages written as proto3
/// JSON and read by the same [ParityReaders] the server's answers are, so the two sides observe
/// alike by construction.
///
/// Budgets, resets, goals and allocations (unit 6a) go through the ledger too; `budget.set` and
/// `reset.create` kept the names of unit 3's stand-ins, which they replaced.
///
/// **The clock is strictly increasing** ([_tick]): the ledger orders the carry-over resets by
/// creation time, and two written within one millisecond would tie and fall back to their random ids,
/// while the server lists them by a microsecond clock. That is a property of the harness, not of the
/// ledger.
///
/// **Envelope entries are written under a clock that runs backwards** ([_backwards]): both sides list
/// that history in the order of recording (ADR-139, ADR-141), so no time may decide it, and a ledger
/// that ordered it by time would list it the wrong way round against the server.
final class StoreBackend extends ParityBackend {
  @override
  String get name => 'local';

  Directory? _directory;
  ZenStore? _zen;
  late PrudentLocalStore _store;
  late Ledger _ledger;
  late Ledger _envelopes;
  late ImportWorkflow _imports;
  late PlanLedger _plans;
  late Analytics _analytics;

  @override
  late final Map<String, ParityOp> ops = {
    'account.create': _guarded(_createAccount),
    'account.balances': _guarded(_balances),
    'account.get': _guarded(_getAccount),
    'account.update': _guarded(_updateAccount),
    'account.delete': _guarded(_deleteAccount),
    'account.list': _guarded(_listAccounts),
    'category.create': _guarded(_createCategory),
    'category.update': _guarded(_updateCategory),
    'category.archive': _guarded(_archiveCategory),
    'category.restore': _guarded(_restoreCategory),
    'category.delete': _guarded(_deleteCategory),
    'category.list': _guarded(_listCategories),
    'record.create': _guarded(_createRecord),
    'record.update': _guarded(_updateRecord),
    'record.delete': _guarded(_deleteRecord),
    'record.list': _guarded(_listRecords),
    'transfer.create': _guarded(_createTransfer),
    'transfer.delete': _guarded(_deleteTransfer),
    'correction.create': _guarded(_createCorrection),
    'correction.delete': _guarded(_deleteCorrection),
    'settings.update': _guarded(_updateSettings),
    'budget.set': _guarded(_setBudget),
    'budget.get': _guarded(_getBudget),
    'budget.delete': _guarded(_deleteBudget),
    'budget.list': _guarded(_listBudgets),
    'budget.summary': _guarded(_budgetSummary),
    'reset.create': _guarded(_createReset),
    // Unit 8b, statement import (ADR-114).
    'import.create': _guarded(_createImport),
    'import.preview': _guarded(_previewImport),
    'import.defaults': _guarded(_importDefaults),
    'import.row': _guarded(_importRow),
    'import.commit': _guarded(_commitImport),
    'import.discard': _guarded(_discardImport),
    'reset.revoke': _guarded(_revokeReset),
    'reset.list': _guarded(_listResets),
    'goal.create': _guarded(_createGoal),
    'goal.get': _guarded(_getGoal),
    'goal.update': _guarded(_updateGoal),
    'goal.complete': _guarded((i, b) => _transition(i, b, _ledger.completeGoal)),
    'goal.archive': _guarded((i, b) => _transition(i, b, _ledger.archiveGoal)),
    'goal.reactivate': _guarded((i, b) => _transition(i, b, _ledger.reactivateGoal)),
    'goal.list': _guarded(_listGoals),
    'goal.progress': _guarded(_goalProgress),
    'allocation.create': _guarded(_createAllocation),
    'allocation.get': _guarded(_getAllocation),
    'allocation.list': _guarded(_listAllocations),
    'envelope.list': _guarded(_listEnvelopes),
    'freemoney.get': _guarded(_freeMoney),
    // Unit 6b, plans (ADR-119). Request bodies are built by this class's helpers on both sides.
    'plan.create': _guarded(_createPlan),
    'plan.update': _guarded(_updatePlan),
    'plan.delete': _guarded(_deletePlan),
    'plan.list': _guarded(_listPlans),
    'occurrence.find': _guarded(_findOccurrence),
    'occurrence.upcoming': _guarded(_upcoming),
    'occurrence.overdue': _guarded(_overdue),
    'occurrence.skip': _guarded(_skip),
    'occurrence.restore': _guarded(_restore),
    'occurrence.confirm': _guarded(_confirm),
    'reminder.list': _guarded(_listReminders),
    'reminder.read': _guarded(_readReminder),
    'reminder.unread': _guarded(_unreadReminder),
    'reminder.readAll': _guarded(_readAllReminders),
    'analytics.spendByCategory': _guarded(_spendByCategory),
    'analytics.spendByPeriod': _guarded(_spendByPeriod),
  };

  int _lastTick = 0;

  int _tick() {
    final now = DateTime.now().millisecondsSinceEpoch;
    _lastTick = now > _lastTick ? now : _lastTick + 1;
    return _lastTick;
  }

  int _lastBackwards = DateTime.now().millisecondsSinceEpoch;

  int _backwards() => _lastBackwards -= 1000;

  @override
  Future<void> open(String scenarioName) async {
    final directory = await Directory.systemTemp.createTemp('prudent_parity_$scenarioName');
    _directory = directory;
    final zen = _ok(await ZenStore.open(directory, deviceName: 'parity', key: List.filled(32, 7)));
    _zen = zen;
    _store = PrudentLocalStore(zen);
    _ledger = Ledger(_store, clock: _tick);
    _envelopes = Ledger(_store, clock: _backwards);
    // The wall clock, as the server's: its importer measures dates from today in UTC.
    _imports = ImportWorkflow(ledger: _store, nowMs: () => DateTime.now().millisecondsSinceEpoch);
    _plans = PlanLedger(_store);
    _analytics = Analytics(_store);
  }

  /// Moves [export] into this backend's store, opened and still empty (unit 10b, ADR-123): the
  /// move-in suite runs a scenario's history on the server, moves the server's export in here, and
  /// then compares every figure on both sides.
  Future<MoveInResult> moveIn(wire.DataExport export) => MoveIn(_store).run(export);

  /// Every integrity issue the store holds now (unit 10b's parity test expects none after a move).
  ZenResult<List<IntegrityIssue>> integrityIssues() => IntegrityRunner(_store).evaluate();

  @override
  Future<void> close() async {
    await _zen?.close();
    await _directory?.delete(recursive: true);
    _zen = null;
    _directory = null;
  }

  // ── Accounts ────────────────────────────────────────────────────────────────────────────────

  Future<StepResult> _createAccount(Map<String, Object?> input, ParityBindings bindings) async {
    final request = wire.CreateAccountRequest()..mergeFromProto3Json(input);
    final account = _settled(_ok(await _ledger.createAccount(request)));
    final json = _json(account);
    return StepResult(
      ParityObservation.accepted({
        'name': ParityReaders.string(json, 'name'),
        'balances': _balanceMap(json),
        'accountNumber': ParityReaders.string(json, 'accountNumber'),
      }),
      createdId: account.id,
    );
  }

  Future<StepResult> _balances(Map<String, Object?> input, ParityBindings bindings) async {
    final account = _settled(_ok(await _ledger.getAccount(bindings.resolve(input['account']))));
    return StepResult(ParityObservation.accepted({'balances': _balanceMap(_json(account))}));
  }

  Future<StepResult> _getAccount(Map<String, Object?> input, ParityBindings bindings) async {
    final account = _settled(
      _ok(await _ledger.getAccount(bindings.idOrLiteral(input['account'])!)),
    );
    return StepResult(ParityObservation.accepted(ParityReaders.account(_json(account))));
  }

  Future<StepResult> _updateAccount(Map<String, Object?> input, ParityBindings bindings) async {
    final body = Map<String, Object?>.of(input)..remove('account');
    final request = wire.UpdateAccountRequest()..mergeFromProto3Json(body);
    final account = _settled(
      _ok(await _ledger.updateAccount(bindings.idOrLiteral(input['account'])!, request)),
    );
    return StepResult(ParityObservation.accepted(ParityReaders.account(_json(account))));
  }

  Future<StepResult> _deleteAccount(Map<String, Object?> input, ParityBindings bindings) async {
    _ok(
      await _ledger.deleteAccount(
        bindings.idOrLiteral(input['account'])!,
        deleteRecords: (input['deleteRecords'] as bool?) ?? false,
      ),
    );
    return StepResult(ParityObservation.accepted());
  }

  Future<StepResult> _listAccounts(Map<String, Object?> input, ParityBindings bindings) async {
    final list = _settled(_ok(await _ledger.listAccounts()));
    final rows = (_json(list)['accounts'] as List<Object?>?) ?? const [];
    return StepResult(
      ParityObservation.accepted({'accounts': ParityReaders.boundNames(rows, bindings)}),
    );
  }

  // ── Categories ──────────────────────────────────────────────────────────────────────────────

  Future<StepResult> _createCategory(Map<String, Object?> input, ParityBindings bindings) async {
    final request = wire.CreateCategoryRequest()..mergeFromProto3Json(input);
    final category = _ok(await _ledger.createCategory(request));
    return StepResult(ParityObservation.accepted(), createdId: category.id);
  }

  Future<StepResult> _updateCategory(Map<String, Object?> input, ParityBindings bindings) async {
    final body = Map<String, Object?>.of(input)..remove('category');
    final request = wire.UpdateCategoryRequest()..mergeFromProto3Json(body);
    final category = _ok(
      await _ledger.updateCategory(bindings.idOrLiteral(input['category'])!, request),
    );
    return StepResult(ParityObservation.accepted(ParityReaders.category(_json(category))));
  }

  Future<StepResult> _archiveCategory(Map<String, Object?> input, ParityBindings bindings) async {
    final category = _ok(await _ledger.archiveCategory(bindings.idOrLiteral(input['category'])!));
    return StepResult(ParityObservation.accepted(ParityReaders.category(_json(category))));
  }

  Future<StepResult> _restoreCategory(Map<String, Object?> input, ParityBindings bindings) async {
    final category = _ok(await _ledger.restoreCategory(bindings.idOrLiteral(input['category'])!));
    return StepResult(ParityObservation.accepted(ParityReaders.category(_json(category))));
  }

  Future<StepResult> _deleteCategory(Map<String, Object?> input, ParityBindings bindings) async {
    _ok(await _ledger.deleteCategory(bindings.idOrLiteral(input['category'])!));
    return StepResult(ParityObservation.accepted());
  }

  Future<StepResult> _listCategories(Map<String, Object?> input, ParityBindings bindings) async {
    final list = _ok(await _ledger.listCategories());
    final rows = (_json(list)['categories'] as List<Object?>?) ?? const [];
    return StepResult(
      ParityObservation.accepted({'categories': ParityReaders.boundNames(rows, bindings)}),
    );
  }

  // ── Records ─────────────────────────────────────────────────────────────────────────────────

  /// The record request every record op builds from a scenario's input: `account` and `category`
  /// are references, the rest is the wire's JSON.
  static Map<String, Object?> recordBody(Map<String, Object?> input, ParityBindings bindings) => {
    'title': input['title'],
    'amountMinor': input['amountMinor'],
    'date': input['date'],
    'categoryId': bindings.idOrLiteral(input['category']),
    'accountId': bindings.idOrLiteral(input['account']),
    'currency': input['currency'],
    if (input.containsKey('payee')) 'payee': input['payee'],
    if (input.containsKey('note')) 'note': input['note'],
  };

  /// What a record step observes (unit 3's shape, kept).
  static Map<String, Object?> recordObservation(Map<String, Object?> json) => {
    'title': ParityReaders.string(json, 'title'),
    'amountMinor': ParityReaders.int64(json, 'amountMinor'),
    'currency': ParityReaders.string(json, 'currency'),
    'date': ParityReaders.string(json, 'date'),
    'payee': json['payee'] as String?,
    'note': json['note'] as String?,
  };

  Future<StepResult> _createRecord(Map<String, Object?> input, ParityBindings bindings) async {
    final request = wire.CreateRecordRequest()
      ..mergeFromProto3Json(_present(recordBody(input, bindings)));
    final record = _ok(await _ledger.createRecord(request));
    return StepResult(
      ParityObservation.accepted(recordObservation(_json(record))),
      createdId: record.id,
    );
  }

  Future<StepResult> _updateRecord(Map<String, Object?> input, ParityBindings bindings) async {
    final request = wire.UpdateRecordRequest()
      ..mergeFromProto3Json(_present(recordBody(input, bindings)));
    final record = _ok(await _ledger.updateRecord(bindings.idOrLiteral(input['record'])!, request));
    return StepResult(ParityObservation.accepted(recordObservation(_json(record))));
  }

  Future<StepResult> _deleteRecord(Map<String, Object?> input, ParityBindings bindings) async {
    _ok(await _ledger.deleteRecord(bindings.idOrLiteral(input['record'])!));
    return StepResult(ParityObservation.accepted());
  }

  Future<StepResult> _listRecords(Map<String, Object?> input, ParityBindings bindings) async {
    int? bound(String key) => switch (input[key]) {
      null => null,
      final String text => int.parse(text),
      final other => throw FormatException('"$key" is a string of minor units, not $other.'),
    };
    final list = _ok(
      await _ledger.listRecords(
        RecordQuery(
          dateFrom: input['dateFrom'] as String?,
          dateTo: input['dateTo'] as String?,
          accountId: bindings.idOrLiteral(input['account']),
          categoryId: bindings.idOrLiteral(input['category']),
          type: input['type'] as String?,
          amountMin: bound('amountMin'),
          amountMax: bound('amountMax'),
          search: input['search'] as String?,
        ),
      ),
    );
    final rows = (_json(list)['records'] as List<Object?>?) ?? const [];
    return StepResult(ParityObservation.accepted(ParityReaders.recordList(rows, bindings)));
  }

  // ── Transfers and corrections ───────────────────────────────────────────────────────────────

  /// The transfer request a scenario's input names: accounts are references.
  static Map<String, Object?> transferBody(Map<String, Object?> input, ParityBindings bindings) => {
    'title': input['title'],
    'fromAmountMinor': input['fromAmountMinor'],
    'fromCurrency': input['fromCurrency'],
    'date': input['date'],
    'fromAccountId': bindings.idOrLiteral(input['fromAccount']),
    'toAccountId': bindings.idOrLiteral(input['toAccount']),
    'toAmountMinor': input['toAmountMinor'],
    'toCurrency': input['toCurrency'],
  };

  Future<StepResult> _createTransfer(Map<String, Object?> input, ParityBindings bindings) async {
    final request = wire.CreateTransferRequest()
      ..mergeFromProto3Json(_present(transferBody(input, bindings)));
    final transfer = _ok(await _ledger.createTransfer(request));
    return StepResult(
      ParityObservation.accepted(ParityReaders.transfer(_json(transfer), bindings)),
      createdId: transfer.id,
    );
  }

  Future<StepResult> _deleteTransfer(Map<String, Object?> input, ParityBindings bindings) async {
    _ok(await _ledger.deleteTransfer(bindings.idOrLiteral(input['transfer'])!));
    return StepResult(ParityObservation.accepted());
  }

  /// The correction request a scenario's input names: the account is a reference.
  static Map<String, Object?> correctionBody(Map<String, Object?> input, ParityBindings bindings) =>
      {
        'accountId': bindings.idOrLiteral(input['account']),
        'currency': input['currency'],
        'balanceMinor': input['balanceMinor'],
        'date': input['date'],
        if (input.containsKey('title')) 'title': input['title'],
        if (input.containsKey('note')) 'note': input['note'],
      };

  Future<StepResult> _createCorrection(Map<String, Object?> input, ParityBindings bindings) async {
    final request = wire.CreateCorrectionRequest()
      ..mergeFromProto3Json(_present(correctionBody(input, bindings)));
    final record = _ok(await _ledger.createCorrection(request));
    return StepResult(
      ParityObservation.accepted(ParityReaders.record(_json(record), bindings)),
      createdId: record.id,
    );
  }

  Future<StepResult> _deleteCorrection(Map<String, Object?> input, ParityBindings bindings) async {
    _ok(await _ledger.deleteCorrection(bindings.idOrLiteral(input['correction'])!));
    return StepResult(ParityObservation.accepted());
  }

  // ── Settings ────────────────────────────────────────────────────────────────────────────────

  Future<StepResult> _updateSettings(Map<String, Object?> input, ParityBindings bindings) async {
    final request = wire.UpdateSettingsRequest()..mergeFromProto3Json(input);
    _ok(await _ledger.updateSettings(request));
    final settings = _ok(await _ledger.getSettings());
    return StepResult(
      ParityObservation.accepted({
        'mainCurrency': ParityReaders.string(_json(settings), 'mainCurrency'),
      }),
    );
  }

  // ── Budgets and resets (unit 6a) ───────────────────────────────────────────────────────────

  Future<StepResult> _setBudget(Map<String, Object?> input, ParityBindings bindings) async {
    final written = _ok(
      await _ledger.setBudget(
        bindings.idOrLiteral(input['category'])!,
        input['month']! as String,
        input['currency']! as String,
        int.parse(input['amountMinor']! as String),
      ),
    );
    return StepResult(
      ParityObservation.accepted({
        ...ParityReaders.budget(_json(written.budget), bindings),
        'created': written.created,
      }),
    );
  }

  Future<StepResult> _getBudget(Map<String, Object?> input, ParityBindings bindings) async {
    final budget = _ok(
      await _ledger.getBudget(
        bindings.idOrLiteral(input['category'])!,
        input['month']! as String,
        input['currency']! as String,
      ),
    );
    return StepResult(ParityObservation.accepted(ParityReaders.budget(_json(budget), bindings)));
  }

  Future<StepResult> _deleteBudget(Map<String, Object?> input, ParityBindings bindings) async {
    _ok(
      await _ledger.deleteBudget(
        bindings.idOrLiteral(input['category'])!,
        input['month']! as String,
        input['currency']! as String,
      ),
    );
    return StepResult(ParityObservation.accepted());
  }

  Future<StepResult> _listBudgets(Map<String, Object?> input, ParityBindings bindings) async {
    final list = _ok(
      await _ledger.listBudgets(
        month: input['month'] as String?,
        categoryId: bindings.idOrLiteral(input['category']),
      ),
    );
    final rows = (_json(list)['budgets'] as List<Object?>?) ?? const [];
    return StepResult(
      ParityObservation.accepted({
        'budgets': ParityReaders.boundRows(
          rows,
          bindings,
          'categoryId',
          (row) => ParityReaders.budget(row, bindings),
        ),
      }),
    );
  }

  Future<StepResult> _budgetSummary(Map<String, Object?> input, ParityBindings bindings) async {
    final summary = _settled(
      _ok(await _ledger.budgetSummary(input['month']! as String, input['currency']! as String)),
    );
    return StepResult(
      ParityObservation.accepted(ParityReaders.budgetSummary(_json(summary), bindings)),
    );
  }

  /// The reset request a scenario's input names: the category is a reference.
  static Map<String, Object?> resetBody(Map<String, Object?> input, ParityBindings bindings) => {
    'categoryId': bindings.idOrLiteral(input['category']),
    'month': input['month'],
    'currency': input['currency'],
    'note': input['note'],
  };

  Future<StepResult> _createReset(Map<String, Object?> input, ParityBindings bindings) async {
    final request = wire.ResetBudgetCarryOverRequest()
      ..mergeFromProto3Json(_present(resetBody(input, bindings)));
    final reset = _ok(await _ledger.resetBudgetCarryOver(request));
    return StepResult(
      ParityObservation.accepted(ParityReaders.reset(_json(reset), bindings)),
      createdId: reset.id,
    );
  }

  Future<StepResult> _revokeReset(Map<String, Object?> input, ParityBindings bindings) async {
    final reset = _ok(await _ledger.revokeBudgetReset(bindings.idOrLiteral(input['reset'])!));
    return StepResult(ParityObservation.accepted(ParityReaders.reset(_json(reset), bindings)));
  }

  Future<StepResult> _listResets(Map<String, Object?> input, ParityBindings bindings) async {
    final list = _ok(
      await _ledger.listBudgetResets(
        categoryId: bindings.idOrLiteral(input['category']),
        currency: input['currency'] as String?,
      ),
    );
    final rows = (_json(list)['resets'] as List<Object?>?) ?? const [];
    return StepResult(
      ParityObservation.accepted({'resets': ParityReaders.boundNames(rows, bindings)}),
    );
  }

  // ── Goals and allocations (unit 6a) ─────────────────────────────────────────────────────────

  /// The goal request a scenario's input names (create and update take the same fields; update
  /// ignores the currency, which the server's update request does not have).
  static Map<String, Object?> goalBody(Map<String, Object?> input, {required bool create}) => {
    'name': input['name'],
    if (create) 'currency': input['currency'],
    'targetAmountMinor': input['targetAmountMinor'],
    if (input.containsKey('targetDate')) 'targetDate': input['targetDate'],
  };

  Future<StepResult> _createGoal(Map<String, Object?> input, ParityBindings bindings) async {
    final request = wire.CreateGoalRequest()
      ..mergeFromProto3Json(_present(goalBody(input, create: true)));
    final goal = _ok(await _ledger.createGoal(request));
    return StepResult(
      ParityObservation.accepted(ParityReaders.goal(_json(goal))),
      createdId: goal.id,
    );
  }

  Future<StepResult> _getGoal(Map<String, Object?> input, ParityBindings bindings) async {
    final goal = _ok(await _ledger.getGoal(bindings.idOrLiteral(input['goal'])!));
    return StepResult(ParityObservation.accepted(ParityReaders.goal(_json(goal))));
  }

  Future<StepResult> _updateGoal(Map<String, Object?> input, ParityBindings bindings) async {
    final request = wire.UpdateGoalRequest()
      ..mergeFromProto3Json(_present(goalBody(input, create: false)));
    final goal = _ok(await _ledger.updateGoal(bindings.idOrLiteral(input['goal'])!, request));
    return StepResult(ParityObservation.accepted(ParityReaders.goal(_json(goal))));
  }

  Future<StepResult> _transition(
    Map<String, Object?> input,
    ParityBindings bindings,
    Future<ZenResult<wire.Goal>> Function(String id) move,
  ) async {
    final goal = _ok(await move(bindings.idOrLiteral(input['goal'])!));
    return StepResult(ParityObservation.accepted(ParityReaders.goal(_json(goal))));
  }

  Future<StepResult> _listGoals(Map<String, Object?> input, ParityBindings bindings) async {
    final list = _ok(await _ledger.listGoals(status: input['status'] as String?));
    final rows = (_json(list)['goals'] as List<Object?>?) ?? const [];
    return StepResult(
      ParityObservation.accepted({'goals': ParityReaders.boundNames(rows, bindings)}),
    );
  }

  Future<StepResult> _goalProgress(Map<String, Object?> input, ParityBindings bindings) async {
    final progress = _json(
      _settled(_ok(await _ledger.goalProgress(asOf: input['asOf'] as String?))),
    );
    return StepResult(
      ParityObservation.accepted({
        'asOf': ParityReaders.string(progress, 'asOf'),
        'goals': ParityReaders.boundRows(
          (progress['goals'] as List<Object?>?) ?? const [],
          bindings,
          'goalId',
          (row) => ParityReaders.goalProgress(row, bindings),
        ),
      }),
    );
  }

  /// The envelope-entry request a scenario's input names: goals are references.
  static Map<String, Object?> allocationBody(Map<String, Object?> input, ParityBindings bindings) =>
      {
        'kind': input['kind'],
        if (input.containsKey('source')) 'sourceGoalId': bindings.idOrLiteral(input['source']),
        if (input.containsKey('target')) 'targetGoalId': bindings.idOrLiteral(input['target']),
        'amountMinor': input['amountMinor'],
        if (input.containsKey('note')) 'note': input['note'],
      };

  Future<StepResult> _createAllocation(Map<String, Object?> input, ParityBindings bindings) async {
    final request = wire.CreateGoalAllocationRequest()
      ..mergeFromProto3Json(_present(allocationBody(input, bindings)));
    final entry = _ok(await _envelopes.createGoalAllocation(request));
    return StepResult(
      ParityObservation.accepted(ParityReaders.allocation(_json(entry), bindings)),
      createdId: entry.id,
    );
  }

  Future<StepResult> _getAllocation(Map<String, Object?> input, ParityBindings bindings) async {
    final entry = _ok(await _ledger.getGoalAllocation(bindings.idOrLiteral(input['allocation'])!));
    return StepResult(ParityObservation.accepted(ParityReaders.allocation(_json(entry), bindings)));
  }

  Future<StepResult> _listAllocations(Map<String, Object?> input, ParityBindings bindings) async {
    final list = _ok(
      await _ledger.listGoalAllocations(goalId: bindings.idOrLiteral(input['goal'])),
    );
    final rows = (_json(list)['allocations'] as List<Object?>?) ?? const [];
    return StepResult(
      ParityObservation.accepted({'allocations': ParityReaders.boundNames(rows, bindings)}),
    );
  }

  Future<StepResult> _listEnvelopes(Map<String, Object?> input, ParityBindings bindings) async {
    final list = _json(_ok(await _ledger.listGoalEnvelopes()));
    return StepResult(
      ParityObservation.accepted({
        'envelopes': ParityReaders.boundRows(
          (list['envelopes'] as List<Object?>?) ?? const [],
          bindings,
          'goalId',
          (row) => ParityReaders.envelope(row, bindings),
        ),
      }),
    );
  }

  Future<StepResult> _freeMoney(Map<String, Object?> input, ParityBindings bindings) async {
    final money = _json(_settled(_ok(await _ledger.freeMoney())));
    return StepResult(
      ParityObservation.accepted(
        ParityReaders.freeMoney(money, input['currency']! as String, bindings),
      ),
    );
  }

  // ── Statement import (unit 8b) ──────────────────────────────────────────────────────────────

  Future<StepResult> _createImport(Map<String, Object?> input, ParityBindings bindings) async {
    final request = wire.CreateImportSessionRequest()
      ..mergeFromProto3Json(ImportParity.createBody(input, bindings));
    final session = _ok(await _imports.create(request));
    return StepResult(
      ParityObservation.accepted(ImportParity.sessionObservation(_json(session), bindings)),
      createdId: session.id,
    );
  }

  Future<StepResult> _previewImport(Map<String, Object?> input, ParityBindings bindings) async {
    final request = wire.PreviewImportSessionRequest()
      ..mergeFromProto3Json(ImportParity.previewBody(input, bindings));
    return _session(
      await _imports.preview(ImportParity.session(input, bindings), request),
      bindings,
    );
  }

  Future<StepResult> _importDefaults(Map<String, Object?> input, ParityBindings bindings) async {
    final request = wire.SetImportDefaultsRequest()
      ..mergeFromProto3Json(ImportParity.defaultsBody(input, bindings));
    return _session(
      await _imports.setDefaults(ImportParity.session(input, bindings), request),
      bindings,
    );
  }

  Future<StepResult> _importRow(Map<String, Object?> input, ParityBindings bindings) async {
    final request = wire.UpdateImportRowRequest()
      ..mergeFromProto3Json(ImportParity.rowBody(input, bindings));
    final answer = _ok(
      await _imports.updateRow(
        ImportParity.session(input, bindings),
        ImportParity.rowNumber(input),
        request,
      ),
    );
    return StepResult(
      ParityObservation.accepted(ImportParity.rowDecisionObservation(_json(answer))),
    );
  }

  Future<StepResult> _commitImport(Map<String, Object?> input, ParityBindings bindings) async {
    final request = wire.CommitImportSessionRequest()
      ..mergeFromProto3Json(ImportParity.commitBody(input));
    return _session(
      await _imports.commit(ImportParity.session(input, bindings), request),
      bindings,
    );
  }

  Future<StepResult> _discardImport(Map<String, Object?> input, ParityBindings bindings) async =>
      _session(await _imports.discard(ImportParity.session(input, bindings)), bindings);

  StepResult _session(ZenResult<wire.ImportSession> answer, ParityBindings bindings) => StepResult(
    ParityObservation.accepted(ImportParity.sessionObservation(_json(_ok(answer)), bindings)),
  );

  // ── Plans, occurrences and reminders (unit 6b) ───────────────────────────────────────────────

  /// The plan request a scenario's input names: account and category are references, the recurrence
  /// and reminder are the wire's JSON as the scenario wrote it.
  static Map<String, Object?> planBody(Map<String, Object?> input, ParityBindings bindings) => {
    'title': input['title'],
    'amountMinor': input['amountMinor'],
    'currency': input['currency'],
    'accountId': bindings.idOrLiteral(input['account']),
    'categoryId': bindings.idOrLiteral(input['category']),
    for (final key in const ['payee', 'note', 'recurrence', 'reminder'])
      if (input.containsKey(key)) key: input[key],
  };

  /// A confirmation's overrides: only what the scenario names, under the wire's names.
  static Map<String, Object?> confirmBody(Map<String, Object?> input, ParityBindings bindings) => {
    if (input.containsKey('date')) 'date': input['date'],
    if (input.containsKey('amountMinor')) 'amountMinor': input['amountMinor'],
    if (input.containsKey('account')) 'accountId': bindings.idOrLiteral(input['account']),
    if (input.containsKey('category')) 'categoryId': bindings.idOrLiteral(input['category']),
  };

  DateTime get _asOf =>
      clock?.now ?? (throw StateError('a time-dependent step ran before the engine pinned a clock'));

  Future<StepResult> _createPlan(Map<String, Object?> input, ParityBindings bindings) async {
    final request = wire.CreatePlanRequest()
      ..mergeFromProto3Json(_present(planBody(input, bindings)));
    final plan = _ok(await _plans.createPlan(request));
    return StepResult(
      ParityObservation.accepted(ParityReaders.plan(_json(plan), bindings)),
      createdId: plan.id,
    );
  }

  Future<StepResult> _updatePlan(Map<String, Object?> input, ParityBindings bindings) async {
    final request = wire.UpdatePlanRequest()
      ..mergeFromProto3Json(_present(planBody(input, bindings)));
    final plan = _ok(await _plans.replacePlan(bindings.idOrLiteral(input['plan'])!, request));
    return StepResult(ParityObservation.accepted(ParityReaders.plan(_json(plan), bindings)));
  }

  Future<StepResult> _deletePlan(Map<String, Object?> input, ParityBindings bindings) async {
    _ok(await _plans.deletePlan(bindings.idOrLiteral(input['plan'])!));
    return StepResult(ParityObservation.accepted());
  }

  Future<StepResult> _listPlans(Map<String, Object?> input, ParityBindings bindings) async {
    final list = _ok(await _plans.listPlans());
    final rows = (_json(list)['plans'] as List<Object?>?) ?? const [];
    return StepResult(ParityObservation.accepted({'plans': ParityReaders.planList(rows, bindings)}));
  }

  Future<StepResult> _findOccurrence(Map<String, Object?> input, ParityBindings bindings) async {
    final occurrence = _ok(
      await _plans.occurrenceOf(
        bindings.idOrLiteral(input['plan'])!,
        input['date']! as String,
        asOf: _asOf,
      ),
    );
    return StepResult(
      ParityObservation.accepted(ParityReaders.occurrence(_json(occurrence), bindings)),
      createdId: occurrence.id,
    );
  }

  Future<StepResult> _upcoming(Map<String, Object?> input, ParityBindings bindings) async {
    final list = _settled(_ok(await _plans.upcoming(days: input['days'] as int?, asOf: _asOf)));
    final rows = (_json(list)['occurrences'] as List<Object?>?) ?? const [];
    return StepResult(ParityObservation.accepted(ParityReaders.occurrenceList(rows, bindings)));
  }

  Future<StepResult> _overdue(Map<String, Object?> input, ParityBindings bindings) async {
    final list = _settled(_ok(await _plans.overdue(asOf: _asOf)));
    final rows = (_json(list)['occurrences'] as List<Object?>?) ?? const [];
    return StepResult(ParityObservation.accepted(ParityReaders.occurrenceList(rows, bindings)));
  }

  Future<StepResult> _skip(Map<String, Object?> input, ParityBindings bindings) async {
    final occurrence = _ok(
      await _plans.skip(bindings.idOrLiteral(input['occurrence'])!, asOf: _asOf),
    );
    return StepResult(
      ParityObservation.accepted(ParityReaders.occurrence(_json(occurrence), bindings)),
    );
  }

  Future<StepResult> _restore(Map<String, Object?> input, ParityBindings bindings) async {
    final occurrence = _ok(
      await _plans.restore(bindings.idOrLiteral(input['occurrence'])!, asOf: _asOf),
    );
    return StepResult(
      ParityObservation.accepted(ParityReaders.occurrence(_json(occurrence), bindings)),
    );
  }

  Future<StepResult> _confirm(Map<String, Object?> input, ParityBindings bindings) async {
    final request = wire.ConfirmOccurrenceRequest()
      ..mergeFromProto3Json(_present(confirmBody(input, bindings)));
    final answer = _ok(
      await _plans.confirm(bindings.idOrLiteral(input['occurrence'])!, request, asOf: _asOf),
    );
    final json = _json(answer);
    return StepResult(
      ParityObservation.accepted({
        'occurrence': ParityReaders.occurrence(
          json['occurrence']! as Map<String, Object?>,
          bindings,
        ),
        'record': ParityReaders.record(json['record']! as Map<String, Object?>, bindings),
      }),
      createdId: answer.record.id,
    );
  }

  Future<StepResult> _listReminders(Map<String, Object?> input, ParityBindings bindings) async {
    final list = _settled(_ok(await _plans.reminders(asOf: _asOf)));
    final rows = (_json(list)['reminders'] as List<Object?>?) ?? const [];
    return StepResult(
      ParityObservation.accepted(ParityReaders.occurrenceList(rows, bindings, nested: true)),
    );
  }

  Future<StepResult> _readReminder(Map<String, Object?> input, ParityBindings bindings) async {
    final due = _ok(await _plans.markRead(bindings.idOrLiteral(input['occurrence'])!, asOf: _asOf));
    return StepResult(ParityObservation.accepted(ParityReaders.reminder(_json(due), bindings)));
  }

  Future<StepResult> _unreadReminder(Map<String, Object?> input, ParityBindings bindings) async {
    final due = _ok(
      await _plans.markUnread(bindings.idOrLiteral(input['occurrence'])!, asOf: _asOf),
    );
    return StepResult(ParityObservation.accepted(ParityReaders.reminder(_json(due), bindings)));
  }

  Future<StepResult> _readAllReminders(Map<String, Object?> input, ParityBindings bindings) async {
    final list = _settled(_ok(await _plans.markAllRead(asOf: _asOf)));
    final rows = (_json(list)['reminders'] as List<Object?>?) ?? const [];
    return StepResult(
      ParityObservation.accepted(ParityReaders.occurrenceList(rows, bindings, nested: true)),
    );
  }

  // ── Analytics (unit 7, ADR-118) ─────────────────────────────────────────────────────────────

  /// `year`, `month` and `count` are JSON numbers; `currency` and `granularity` are sent as they
  /// are, so a scenario can send a lower-case or invalid one on purpose.
  Future<StepResult> _spendByCategory(Map<String, Object?> input, ParityBindings bindings) async {
    final answer = _settled(
      _ok(
        await _analytics.spendByCategory(
          currency: input['currency'] as String?,
          year: input['year'] as int?,
          month: input['month'] as int?,
        ),
      ),
    );
    return StepResult(
      ParityObservation.accepted(ParityReaders.spendByCategory(_json(answer), bindings)),
    );
  }

  Future<StepResult> _spendByPeriod(Map<String, Object?> input, ParityBindings bindings) async {
    final answer = _settled(
      _ok(
        await _analytics.spendByPeriod(
          currency: input['currency'] as String?,
          granularity: input['granularity'] as String?,
          count: input['count'] as int?,
        ),
      ),
    );
    return StepResult(ParityObservation.accepted(ParityReaders.spendByPeriod(_json(answer))));
  }

  // ── Plumbing ────────────────────────────────────────────────────────────────────────────────

  /// A refusal — the ledger's, or a rule's thrown here — becomes the refused observation. Any other
  /// failure is a bug in a rule, a store or a scenario and propagates, so the engine fails the step.
  ParityOp _guarded(Future<StepResult> Function(Map<String, Object?>, ParityBindings) op) =>
      (input, bindings) async {
        try {
          return await op(input, bindings);
        } on Refusal catch (refusal) {
          return StepResult(ParityObservation.refused(refusal.status));
        } on _Refused catch (refused) {
          return StepResult(ParityObservation.refused(refused.status));
        }
      };

  /// The value of [result]; a ledger refusal is thrown as [_Refused], anything else as a failure.
  static T _ok<T>(ZenResult<T> result) => switch (result) {
    ZenSuccess(:final data) => data,
    ZenFailure(:final error) => switch (LedgerErrors.statusOf(error)) {
      final int status => throw _Refused(status),
      null => throw StateError('the store failed: ${error.runtimeType}: ${error.message}'),
    },
  };

  /// One store, one device: nothing can be in conflict, so a figure that leaves something out is a
  /// bug, never a value to compare.
  static T _settled<T>(Settled<T> answer) {
    if (!answer.isSettled) throw StateError('a parity figure left out ${answer.unsettled}');
    return answer.value;
  }

  static Map<String, Object?> _json(GeneratedMessage message) =>
      message.toProto3Json() as Map<String, Object?>;

  /// [body] without its null values: proto3 JSON reads `null` as "unset" for some fields and refuses
  /// it for others, and an absent key is what the server's request would have had.
  static Map<String, Object?> _present(Map<String, Object?> body) => {
    for (final MapEntry(:key, :value) in body.entries) key: ?value,
  };

  static Map<String, String> _balanceMap(Map<String, Object?> account) {
    final entries = [
      for (final b
          in ((account['balances'] as List<Object?>?) ?? const []).cast<Map<String, Object?>>())
        MapEntry(ParityReaders.string(b, 'currency'), ParityReaders.int64(b, 'amountMinor')),
    ]..sort((a, b) => a.key.compareTo(b.key));
    return Map.fromEntries(entries);
  }
}

final class _Refused implements Exception {
  final int status;
  const _Refused(this.status);
}
