import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderOrFamily;
import 'package:intl/intl.dart';
import 'package:zen_core/zen_core.dart';

import 'package:prudent_proto/generated/prudent/v1/accounts.pb.dart';
import 'package:prudent_proto/generated/prudent/v1/analytics.pb.dart';
import 'package:prudent_proto/generated/prudent/v1/budgets.pb.dart';
import 'package:prudent_proto/generated/prudent/v1/categories.pb.dart';
import 'package:prudent_proto/generated/prudent/v1/goal_allocations.pb.dart';
import 'package:prudent_proto/generated/prudent/v1/goals.pb.dart';
import 'package:prudent_proto/generated/prudent/v1/plans.pb.dart';
import 'package:prudent_proto/generated/prudent/v1/records.pb.dart';
import 'package:prudent_proto/generated/prudent/v1/reminders.pb.dart';
import 'package:prudent_proto/generated/prudent/v1/settings.pb.dart';
import 'drop_read.dart';
import 'overview/planned_cash_flow.dart';
import 'plan/settled_planned.dart';
import 'prudent_repository.dart';
import 'record/record_filter.dart';
import 'settled_figures.dart';

/// The server client. Overridden in [ProviderScope] with an instance sharing the session
/// http.Client (see main.dart), so it must be provided by the app.
///
/// It is also what ties the providers below to one person (ADR-197). The server-connected app overrides
/// it again in a scope of its own for each person who signs in (`PersonScope`), and Riverpod then keeps
/// in that scope every provider that names this one among its `dependencies`, directly or through
/// another. When the person changes the scope is disposed, with all they had read. Invalidating would
/// not do: an invalidated provider still answers its old value until the new one arrives, and for as
/// long as the new one fails.
///
/// So a provider that holds anything of the person's — read from here, or chosen by them, like
/// [recordFilterProvider] — names in `dependencies` this provider and every such provider it uses. One
/// that reads this and does not say so throws the first time it is read in a debug build or a test. One
/// that only holds a choice does not throw, so that is for its author to remember.
///
/// A request can outlive the scope it was sent from. Whatever sets a state or reads a provider after an
/// `await` asks `ref.mounted` first and otherwise leaves quietly: the server has done what was asked,
/// and nobody is left here to be shown it. `late_answer_test.dart` holds every such change to it.
final prudentRepositoryProvider = Provider<PrudentRepository>((ref) {
  throw UnimplementedError('prudentRepositoryProvider must be overridden');
}, dependencies: const []);

/// The languages Prudent ships — the application's decision (jZen ADR-044), not a ceiling
/// inherited from `ZenLocales.shipped` (`{en, uk}`). Framework screens degrade to English for
/// `pl`, and Prudent supplies its own delegates so its own screens do not have to.
const List<String> prudentSupportedLocales = ['en', 'uk', 'pl'];

/// The language list the device is set to, most preferred first, as language tags.
///
/// A provider so a test can say what the device speaks; the default is the platform's own list.
final deviceLanguagesProvider = Provider<List<String>>(
  (ref) => [for (final l in PlatformDispatcher.instance.locales) l.toLanguageTag()],
);

/// How the chosen language is remembered across launches.
///
/// The default keeps it in memory only, which is what a test wants; both apps' `main` override it
/// with the persisted one (`loadPersistedLocale`), so a language picked in Settings is still
/// picked after a restart.
final localePreferenceProvider = Provider<ZenLocalePreference>(
  (ref) => ZenLocalePreference(supported: prudentSupportedLocales, store: ZenMemoryLocaleStore()),
);

/// The current UI locale, one of [prudentSupportedLocales].
///
/// Three jobs, kept on one provider so a language switch is honest end to end: it is
/// `MaterialApp.locale`, so every generated accessor re-renders; its language tag is what
/// `ZenClient` sends as `Accept-Language` on every request (ADR-007) — including
/// `POST /auth/register`, where the server seeds `users.language`; and it is remembered on the
/// device. It starts in the person's earlier choice, else the device's language if Prudent ships
/// it, else English (`ZenLocalePreference.initial`) — with no server involved, because the sign-in
/// screen is shown before any session exists. The stored tag is checked against
/// [prudentSupportedLocales] on every read, so one a later release dropped falls through.
class LocaleNotifier extends Notifier<Locale> {
  @override
  Locale build() =>
      Locale(ref.read(localePreferenceProvider).initial(ref.read(deviceLanguagesProvider)));

  /// Switches the language now and remembers it. The screens change first, so the switch is
  /// immediate; a failed write is then thrown to the caller rather than swallowed, because the
  /// choice would not survive a restart and that is worth knowing about.
  Future<void> setLocale(Locale locale) async {
    final preference = ref.read(localePreferenceProvider);
    final language = preference.match(locale.languageCode);
    if (language == null) {
      throw ArgumentError.value(locale, 'locale', 'is not a supported language');
    }
    state = Locale(language);
    await preference.choose(language);
  }
}

final localeProvider = NotifierProvider<LocaleNotifier, Locale>(LocaleNotifier.new);

// ---------------------------------------------------------------------------------------------
// Records
// ---------------------------------------------------------------------------------------------

/// The records list's active filter (jlogicsoftware/prudent#52). A plain [Notifier] rather than a
/// bare [StateProvider] only so [clear] reads as a named action at call sites (the records filter
/// sheet's "Clear all").
class RecordFilterNotifier extends Notifier<RecordFilter> {
  @override
  RecordFilter build() => RecordFilter.empty;

  void apply(RecordFilter filter) => state = filter;

  /// Resets every criterion. Re-fetching with no filter restores the full list — nothing is
  /// mutated or deleted, so no data is lost by clearing.
  void clear() => state = RecordFilter.empty;
}

final recordFilterProvider = NotifierProvider<RecordFilterNotifier, RecordFilter>(
  RecordFilterNotifier.new,
  // Not read, but chosen by the person, and it can name their accounts and categories.
  dependencies: [prudentRepositoryProvider],
);

class RecordsNotifier extends AsyncNotifier<List<Record>> {
  PrudentRepository get _repository => ref.read(prudentRepositoryProvider);

  List<Record> _ordered(List<Record> records) => records
    ..sort((a, b) {
      final date = b.date.compareTo(a.date);
      return date != 0 ? date : a.id.compareTo(b.id);
    });

  @override
  Future<List<Record>> build() async {
    final filter = ref.watch(recordFilterProvider);
    final result = await _repository.listRecords(filter: filter);
    return result.fold((response) => response.records, (error) => throw error);
  }

  /// Drops what is calculated from income and expense records, after one is added, edited or
  /// deleted: the accounts' DERIVED balances (ADR-014), the budgets, the analytics totals and the
  /// free money for goals. No Account row changes, so only reading again shows the new balances.
  /// Transfers and corrections move balances but are not spending, so they drop less.
  void _invalidateRecordFigures() {
    ref.dropRead(accountsProvider);
    ref.dropRead(budgetSummaryProvider);
    ref.dropRead(spendByCategoryProvider);
    ref.dropRead(spendByPeriodProvider);
    ref.dropRead(goalFreeMoneyProvider);
  }

  Future<void> addRecord(CreateRecordRequest request) async {
    final result = await _repository.createRecord(request);
    final record = result.fold((r) => r, (error) => throw error);
    if (!ref.mounted) return;
    state = AsyncValue.data(_ordered([...?state.value, record]));
    _invalidateRecordFigures();
  }

  /// Makes a deleted record again, for the Undo its message offers. The message is drawn over the app
  /// and nothing takes it down when the person changes (jZenDev/jZen#384), so it can be tapped once
  /// these records are nobody's here. Then there is nothing to do: they are not the next one's to restore.
  Future<void> restoreRecord(CreateRecordRequest request) async {
    if (ref.mounted) await addRecord(request);
  }

  Future<void> editRecord(String id, UpdateRecordRequest request) async {
    final result = await _repository.updateRecord(id, request);
    final updated = result.fold((r) => r, (error) => throw error);
    if (!ref.mounted) return;
    state = AsyncValue.data(_ordered([
      for (final r in state.value ?? const <Record>[]) if (r.id == id) updated else r,
    ]));
    _invalidateRecordFigures();
  }

  /// Deletes immediately; the caller re-creates on undo (a new server-minted id — there is no
  /// deferred/pending-delete state to keep honest against a server that might already have acted).
  Future<void> removeRecord(String id) async {
    final removed = state.value?.where((r) => r.id == id).firstOrNull;
    final result = await _repository.deleteRecord(id);
    result.fold((_) => null, (error) => throw error);
    if (!ref.mounted) return;
    // Deleting the record a confirmation made reopens its occurrence (ADR-040): it is expected
    // again, can be due in the reminder centre, and can be a notification to deliver again.
    if (removed != null && removed.planOccurrenceId.isNotEmpty) {
      ref.dropRead(plannedOccurrencesProvider);
      ref.dropRead(planOccurrencesProvider);
      ref.dropRead(remindersProvider);
      ref.read(reminderScheduleRevisionProvider.notifier).bump();
    }
    state = AsyncValue.data([
      for (final r in state.value ?? const <Record>[]) if (r.id != id) r,
    ]);
    _invalidateRecordFigures();
  }

  /// Creates a same-currency transfer (jlogicsoftware/prudent#32) and adds both legs to state.
  ///
  /// Also invalidates [accountsProvider]: a transfer moves two accounts' DERIVED balances
  /// (ADR-014) without ever touching an Account row, so re-fetching accounts is the only way the
  /// balance shown anywhere picks up the move.
  Future<Transfer> addTransfer(CreateTransferRequest request) async {
    final result = await _repository.createTransfer(request);
    final transfer = result.fold((t) => t, (error) => throw error);
    if (!ref.mounted) return transfer;
    state = AsyncValue.data(_ordered([...?state.value, transfer.fromRecord, transfer.toRecord]));
    ref.dropRead(accountsProvider);
    ref.dropRead(goalFreeMoneyProvider);
    return transfer;
  }

  /// Deletes both legs of a transfer by their shared id.
  Future<void> removeTransfer(String transferId) async {
    final result = await _repository.deleteTransfer(transferId);
    result.fold((_) => null, (error) => throw error);
    if (!ref.mounted) return;
    state = AsyncValue.data([
      for (final r in state.value ?? const <Record>[]) if (r.transferId != transferId) r,
    ]);
    ref.dropRead(accountsProvider);
    ref.dropRead(goalFreeMoneyProvider);
  }

  /// Records an explicit balance correction (M1, jlogicsoftware/prudent#53) and adds it to state.
  ///
  /// Also invalidates [accountsProvider]: a correction moves an account's DERIVED balance
  /// (ADR-014) without ever touching an Account row, exactly like [addTransfer].
  Future<Record> addCorrection(CreateCorrectionRequest request) async {
    final result = await _repository.createCorrection(request);
    final correction = result.fold((r) => r, (error) => throw error);
    if (!ref.mounted) return correction;
    state = AsyncValue.data(_ordered([...?state.value, correction]));
    ref.dropRead(accountsProvider);
    ref.dropRead(goalFreeMoneyProvider);
    return correction;
  }

  /// Deletes a balance correction by its own id — a correction is a single record, unlike a
  /// transfer's two linked legs.
  Future<void> removeCorrection(String id) async {
    final result = await _repository.deleteCorrection(id);
    result.fold((_) => null, (error) => throw error);
    if (!ref.mounted) return;
    state = AsyncValue.data([
      for (final r in state.value ?? const <Record>[]) if (r.id != id) r,
    ]);
    ref.dropRead(accountsProvider);
    ref.dropRead(goalFreeMoneyProvider);
  }
}

final recordsProvider = AsyncNotifierProvider<RecordsNotifier, List<Record>>(
  RecordsNotifier.new,
  dependencies: [prudentRepositoryProvider, recordFilterProvider],
);

/// One category's records, whatever the records tab is filtered to: [recordsProvider] holds that
/// filtered list, which can leave the category looking empty. It is watched only so that this is
/// read again whenever records change.
final categoryRecordsProvider =
    FutureProvider.autoDispose.family<List<Record>, String>((ref, categoryId) async {
      ref.watch(recordsProvider);
      final result = await ref
          .watch(prudentRepositoryProvider)
          .listRecords(filter: RecordFilter(categoryId: categoryId));
      return result.fold((response) => response.records, (error) => throw error);
    }, dependencies: [prudentRepositoryProvider, recordsProvider]);

// ---------------------------------------------------------------------------------------------
// Accounts
// ---------------------------------------------------------------------------------------------

class AccountsNotifier extends AsyncNotifier<List<Account>> {
  PrudentRepository get _repository => ref.read(prudentRepositoryProvider);

  /// By account id, what the balances in [state] leave out while two devices disagree about it
  /// (ADR-113), from the same answer as the accounts. Always empty from the server. Read through
  /// [unsettledBalancesProvider], which is in this library.
  Map<String, List<String>> _unsettled = const {};

  /// The accounts no total counts yet (ADR-200), from the same answer; read through
  /// [disputedInTotalProvider].
  Set<String> _disputedInTotal = const {};

  @override
  Future<List<Account>> build() async {
    final result = await _repository.listAccounts();
    final answer = result.fold((settled) => settled, (error) => throw error);
    _unsettled = answer.unsettled;
    _disputedInTotal = answer.disputedInTotal;
    return answer.accounts;
  }

  Future<void> addAccount(CreateAccountRequest request) async {
    final result = await _repository.createAccount(request);
    final account = result.fold((a) => a, (error) => throw error);
    if (!ref.mounted) return;
    state = AsyncValue.data([...?state.value, account]);
    ref.dropRead(goalFreeMoneyProvider);
  }

  Future<void> editAccount(String id, UpdateAccountRequest request) async {
    final result = await _repository.updateAccount(id, request);
    final updated = result.fold((a) => a, (error) => throw error);
    if (!ref.mounted) return;
    state = AsyncValue.data([
      for (final a in state.value ?? const <Account>[]) if (a.id == id) updated else a,
    ]);
    ref.dropRead(goalFreeMoneyProvider);
  }

  /// Deletes an account; with [deleteRecords], every record of it too, in one server transaction
  /// (jlogicsoftware/prudent#201). Nothing here changes unless the server succeeded, so a refusal
  /// leaves every list as it was.
  Future<void> removeAccount(String id, {bool deleteRecords = false}) async {
    final result = await _repository.deleteAccount(id, deleteRecords: deleteRecords);
    result.fold((_) => null, (error) => throw error);
    if (!ref.mounted) return;
    state = AsyncValue.data([
      for (final a in state.value ?? const <Account>[]) if (a.id != id) a,
    ]);
    ref.dropRead(goalFreeMoneyProvider);
    if (deleteRecords) {
      // Everything calculated from the ledger has moved. A transfer's other leg went too, so
      // another account's balance changed as well and the accounts are refetched rather than
      // filtered. A confirming record that went reopens its occurrence (ADR-040), which can be a
      // reminder to deliver again.
      ref.invalidateSelf();
      ref.dropRead(recordsProvider);
      ref.dropRead(budgetSummaryProvider);
      ref.dropRead(spendByCategoryProvider);
      ref.dropRead(spendByPeriodProvider);
      ref.dropRead(plannedOccurrencesProvider);
      ref.dropRead(planOccurrencesProvider);
      ref.dropRead(remindersProvider);
      ref.read(reminderScheduleRevisionProvider.notifier).bump();
    }
  }
}

final accountsProvider = AsyncNotifierProvider<AccountsNotifier, List<Account>>(
  AccountsNotifier.new,
  dependencies: [prudentRepositoryProvider],
);

/// What each account's balances leave out while two devices disagree about it (ADR-113): read with
/// [accountsProvider] and rebuilt with it, so a balance and its caveat come from one answer. A
/// screen that shows a balance shows `UnsettledBalanceNote` beside it when its account is here.
final unsettledBalancesProvider = Provider<Map<String, List<String>>>((ref) {
  ref.watch(accountsProvider);
  return ref.read(accountsProvider.notifier)._unsettled;
}, dependencies: [accountsProvider]);

/// The accounts the devices disagree about counting in a total (ADR-200), read with
/// [accountsProvider]. A total leaves them out and says so.
final disputedInTotalProvider = Provider<Set<String>>((ref) {
  ref.watch(accountsProvider);
  return ref.read(accountsProvider.notifier)._disputedInTotal;
}, dependencies: [accountsProvider]);

// ---------------------------------------------------------------------------------------------
// Categories
// ---------------------------------------------------------------------------------------------

class CategoriesNotifier extends AsyncNotifier<List<Category>> {
  PrudentRepository get _repository => ref.read(prudentRepositoryProvider);

  @override
  Future<List<Category>> build() async {
    final result = await _repository.listCategories();
    return result.fold((response) => response.categories, (error) => throw error);
  }

  Future<void> addCategory(CreateCategoryRequest request) async {
    final result = await _repository.createCategory(request);
    final category = result.fold((c) => c, (error) => throw error);
    if (!ref.mounted) return;
    state = AsyncValue.data([...?state.value, category]);
  }

  Future<void> editCategory(String id, UpdateCategoryRequest request) async {
    final result = await _repository.updateCategory(id, request);
    final updated = result.fold((c) => c, (error) => throw error);
    if (!ref.mounted) return;
    state = AsyncValue.data([
      for (final c in state.value ?? const <Category>[]) if (c.id == id) updated else c,
    ]);
  }

  Future<void> removeCategory(String id) async {
    final result = await _repository.deleteCategory(id);
    result.fold((_) => null, (error) => throw error);
    if (!ref.mounted) return;
    state = AsyncValue.data([
      for (final c in state.value ?? const <Category>[]) if (c.id != id) c,
    ]);
  }
}

final categoriesProvider = AsyncNotifierProvider<CategoriesNotifier, List<Category>>(
  CategoriesNotifier.new,
  dependencies: [prudentRepositoryProvider],
);

// ---------------------------------------------------------------------------------------------
// Settings — a singleton, not a collection (settings.proto)
// ---------------------------------------------------------------------------------------------

class SettingsNotifier extends AsyncNotifier<Settings> {
  PrudentRepository get _repository => ref.read(prudentRepositoryProvider);

  @override
  Future<Settings> build() async {
    final result = await _repository.getSettings();
    return result.fold((settings) => settings, (error) => throw error);
  }

  Future<void> updateSettings(UpdateSettingsRequest request) async {
    final result = await _repository.updateSettings(request);
    final settings = result.fold((s) => s, (error) => throw error);
    if (!ref.mounted) return;
    state = AsyncValue.data(settings);
  }
}

final settingsProvider = AsyncNotifierProvider<SettingsNotifier, Settings>(
  SettingsNotifier.new,
  dependencies: [prudentRepositoryProvider],
);

// ---------------------------------------------------------------------------------------------
// Analytics — read-only, always scoped to one currency (analytics.proto, ADR-014)
// ---------------------------------------------------------------------------------------------

/// The set of currencies across every account the user holds, main currency first when it is one
/// of them — the options a currency picker on the chart/analytics screens offers. Never a blended
/// list that pretends currencies can be summed; this is only ever used to pick ONE to view.
final analyticsCurrenciesProvider = Provider<List<String>>((ref) {
  final accounts = ref.watch(accountsProvider).value ?? const <Account>[];
  final mainCurrency = ref.watch(settingsProvider).value?.mainCurrency;
  final currencies = <String>{
    for (final account in accounts)
      for (final balance in account.balances) balance.currency,
  };
  final ordered = currencies.toList()..sort();
  if (mainCurrency != null && ordered.remove(mainCurrency)) {
    ordered.insert(0, mainCurrency);
  }
  return ordered;
}, dependencies: [accountsProvider, settingsProvider]);

@immutable
class SpendByCategoryParams {
  const SpendByCategoryParams({required this.currency, required this.year, this.month});

  final String currency;
  final int year;
  final int? month;

  @override
  bool operator ==(Object other) =>
      other is SpendByCategoryParams &&
      other.currency == currency &&
      other.year == year &&
      other.month == month;

  @override
  int get hashCode => Object.hash(currency, year, month);
}

final spendByCategoryProvider =
    FutureProvider.autoDispose.family<SettledFigures<SpendByCategoryResponse>, SpendByCategoryParams>((
      ref,
      params,
    ) async {
      final repository = ref.watch(prudentRepositoryProvider);
      final result = await repository.spendByCategory(
        currency: params.currency,
        year: params.year,
        month: params.month,
      );
      return result.fold((response) => response, (error) => throw error);
    }, dependencies: [prudentRepositoryProvider]);

@immutable
class SpendByPeriodParams {
  const SpendByPeriodParams({required this.currency, required this.granularity, required this.count});

  final String currency;
  final String granularity;
  final int count;

  @override
  bool operator ==(Object other) =>
      other is SpendByPeriodParams &&
      other.currency == currency &&
      other.granularity == granularity &&
      other.count == count;

  @override
  int get hashCode => Object.hash(currency, granularity, count);
}

final spendByPeriodProvider =
    FutureProvider.autoDispose.family<SettledFigures<SpendByPeriodResponse>, SpendByPeriodParams>((
      ref,
      params,
    ) async {
      final repository = ref.watch(prudentRepositoryProvider);
      final result = await repository.spendByPeriod(
        currency: params.currency,
        granularity: params.granularity,
        count: params.count,
      );
      return result.fold((response) => response, (error) => throw error);
    }, dependencies: [prudentRepositoryProvider]);

// ---------------------------------------------------------------------------------------------
// Planned cash flow — expected money, never part of an actual balance (M2, plans.proto)
// ---------------------------------------------------------------------------------------------

/// Whether the overview includes planned cash flow (jlogicsoftware/prudent#58). A per-session view
/// choice rather than a server setting: it changes what one screen draws, not what any figure
/// means, so nothing about it belongs in `settings.proto`. On by default, because the section is
/// separate from the balances and hiding it is one tap.
class PlannedCashFlowVisibleNotifier extends Notifier<bool> {
  @override
  bool build() => true;

  void set(bool visible) => state = visible;
}

final plannedCashFlowVisibleProvider = NotifierProvider<PlannedCashFlowVisibleNotifier, bool>(
  PlannedCashFlowVisibleNotifier.new,
  dependencies: [prudentRepositoryProvider],
);

/// Every occurrence the user still has to resolve: the overdue ones, then those due within
/// [plannedCashFlowDays]. Both views generate what they read (ADR-039), so this is the only fetch
/// the overview needs. Auto-disposed so hiding the section stops watching it, and a return to the
/// overview reads fresh data — a confirmation elsewhere changes what is still expected.
///
/// The answer carries the plans the two views leave out while devices disagree about them
/// (ADR-163), so the section can say what its figures leave out.
final plannedOccurrencesProvider = FutureProvider.autoDispose<SettledPlanned<List<PlanOccurrence>>>((
  ref,
) async {
  final repository = ref.watch(prudentRepositoryProvider);
  final overdue = await repository.listOverdueOccurrences();
  final upcoming = await repository.listUpcomingOccurrences(days: plannedCashFlowDays);
  return SettledPlanned.join(
    overdue.fold((answer) => answer, (error) => throw error),
    upcoming.fold((answer) => answer, (error) => throw error),
    (overdue, upcoming) => [...overdue.occurrences, ...upcoming.occurrences],
  );
}, dependencies: [prudentRepositoryProvider]);

/// Every plan the user has, as the server (or the device's ledger) lists them: the plans screen's
/// list. Auto-disposed so a return to the screen reads fresh data; [PlanActions] invalidates it.
final plansProvider = FutureProvider.autoDispose<List<Plan>>((ref) async {
  final result = await ref.watch(prudentRepositoryProvider).listPlans();
  return result.fold((response) => response.plans, (error) => throw error);
}, dependencies: [prudentRepositoryProvider]);

/// How far ahead a plan's own occurrence list looks. The longest the server accepts is 366 days
/// (`GET /api/v1/occurrences/upcoming`), and a yearly plan's next occurrence is always inside it.
const planOccurrencesDays = 366;

/// The occurrences of one plan that are still open or recently resolved: its overdue ones, then
/// those within [planOccurrencesDays], in the order the server gave them (date, then id). The server
/// has no per-plan route, so this reads both views and keeps the plan's own; both generate what they
/// read (ADR-039), so nothing here works out a date.
///
/// The answer says whether this plan is one the views leave out while devices disagree about it
/// (ADR-163); the other plans the views leave out are not this page's to name.
final planOccurrencesProvider = FutureProvider.autoDispose
    .family<SettledPlanned<List<PlanOccurrence>>, String>((ref, planId) async {
      final repository = ref.watch(prudentRepositoryProvider);
      final overdue = await repository.listOverdueOccurrences();
      final upcoming = await repository.listUpcomingOccurrences(days: planOccurrencesDays);
      final both = SettledPlanned.join(
        overdue.fold((answer) => answer, (error) => throw error),
        upcoming.fold((answer) => answer, (error) => throw error),
        (overdue, upcoming) => [
          ...overdue.occurrences,
          ...upcoming.occurrences,
        ].where((o) => o.planId == planId).toList(growable: false),
      );
      return SettledPlanned(both.value, [
        for (final left in both.leftOutPlans)
          if (left == planId) left,
      ]);
    }, dependencies: [prudentRepositoryProvider]);

// ---------------------------------------------------------------------------------------------
// Reminders — due and overdue planned occurrences, and whether each has been read (M5,
// reminders.proto, ADR-055)
// ---------------------------------------------------------------------------------------------

/// Every reminder due or overdue now, oldest date first.
///
/// A reminder is calculated by the server on every read, from the occurrence's date, its plan's
/// lead time and its plan's own calendar day, so this only fetches and never works out what is due.
/// The one thing the client changes is the read flag; each change replaces the reminder the server
/// answered with rather than flipping a local bit, so what is drawn is what is stored. Anything
/// that resolves an occurrence ends its reminder, which [OccurrenceActions] refetches.
///
/// The list carries the plans it leaves out while devices disagree about them (ADR-163), so the
/// reminder centre can say so; a change of one reminder keeps that caveat.
class RemindersNotifier extends AsyncNotifier<SettledPlanned<List<DueReminder>>> {
  PrudentRepository get _repository => ref.read(prudentRepositoryProvider);

  @override
  Future<SettledPlanned<List<DueReminder>>> build() async {
    final result = await _repository.listReminders();
    return result.fold((answer) => answer.withValue(answer.value.reminders), (error) => throw error);
  }

  Future<void> markRead(String occurrenceId) async {
    final result = await _repository.markReminderRead(occurrenceId);
    _replace(result.fold((reminder) => reminder, (error) => throw error));
  }

  Future<void> markUnread(String occurrenceId) async {
    final result = await _repository.markReminderUnread(occurrenceId);
    _replace(result.fold((reminder) => reminder, (error) => throw error));
  }

  Future<void> markAllRead() async {
    final result = await _repository.markAllRemindersRead();
    final answer = result.fold((a) => a, (error) => throw error);
    if (!ref.mounted) return;
    state = AsyncValue.data(answer.withValue(answer.value.reminders));
  }

  void _replace(DueReminder reminder) {
    if (!ref.mounted) return;
    final current = state.value ?? const SettledPlanned<List<DueReminder>>([]);
    state = AsyncValue.data(
      current.withValue([
        for (final r in current.value)
          if (r.occurrence.id == reminder.occurrence.id) reminder else r,
      ]),
    );
  }
}

final remindersProvider = AsyncNotifierProvider<RemindersNotifier, SettledPlanned<List<DueReminder>>>(
  RemindersNotifier.new,
  dependencies: [prudentRepositoryProvider],
);

/// How many reminders are unread: what the bell's badge shows. Zero while loading or after a
/// failed load, because a badge that guesses is worse than none.
final unreadReminderCountProvider = Provider<int>(
  (ref) => (ref.watch(remindersProvider).value?.value ?? const <DueReminder>[]).where((r) => !r.read).length,
  dependencies: [remindersProvider],
);

/// Resolving a planned occurrence from the screen a reminder opens: skip, restore, or confirm it
/// as planned (M2, ADR-039, ADR-040).
///
/// Each one changes what the reminder centre and the overview's planned cash flow show, so each
/// invalidates them. Confirming also writes the actual record, which changes balances, budgets and
/// free money exactly as a record added by hand does, so it invalidates what those read.
class OccurrenceActions {
  OccurrenceActions(this._ref);

  final Ref _ref;

  PrudentRepository get _repository => _ref.read(prudentRepositoryProvider);

  Future<PlanOccurrence> skip(String id) async {
    final result = await _repository.skipOccurrence(id);
    final occurrence = result.fold((o) => o, (error) => throw error);
    _refreshPlanned();
    return occurrence;
  }

  Future<PlanOccurrence> restore(String id) async {
    final result = await _repository.restoreOccurrence(id);
    final occurrence = result.fold((o) => o, (error) => throw error);
    _refreshPlanned();
    return occurrence;
  }

  /// Confirms [id] exactly as planned — the date, amount, account and category the plan gives.
  Future<PlanOccurrence> confirm(String id) async {
    final result = await _repository.confirmOccurrence(id);
    final confirmed = result.fold((r) => r, (error) => throw error);
    _refreshPlanned();
    _ref.dropRead(recordsProvider);
    _ref.dropRead(accountsProvider);
    _ref.dropRead(budgetSummaryProvider);
    _ref.dropRead(spendByCategoryProvider);
    _ref.dropRead(spendByPeriodProvider);
    _ref.dropRead(goalFreeMoneyProvider);
    return confirmed.occurrence;
  }

  void _refreshPlanned() {
    if (!_ref.mounted) return;
    _ref.dropRead(remindersProvider);
    _ref.dropRead(plannedOccurrencesProvider);
    _ref.dropRead(planOccurrencesProvider);
    _ref.read(reminderScheduleRevisionProvider.notifier).bump();
  }
}

final occurrenceActionsProvider = Provider<OccurrenceActions>(
  OccurrenceActions.new,
  dependencies: [prudentRepositoryProvider],
);

/// Creating, editing and deleting a plan, which changes whether and when its occurrences' reminders
/// fire (M5, ADR-054, ADR-057). The repository carries the same calls; this is what a screen uses,
/// so the device's notifications follow the change.
class PlanActions {
  PlanActions(this._ref);

  final Ref _ref;

  PrudentRepository get _repository => _ref.read(prudentRepositoryProvider);

  Future<Plan> create(CreatePlanRequest request) async {
    final result = await _repository.createPlan(request);
    return _changed(result.fold((plan) => plan, (error) => throw error));
  }

  Future<Plan> update(String id, UpdatePlanRequest request) async {
    final result = await _repository.updatePlan(id, request);
    return _changed(result.fold((plan) => plan, (error) => throw error));
  }

  /// Deleting a plan detaches the records its confirmed occurrences wrote (they stay, with no plan
  /// link), so what lists records is read again too.
  Future<Plan> delete(String id) async {
    final result = await _repository.deletePlan(id);
    final deleted = _changed(result.fold((plan) => plan, (error) => throw error));
    _ref.dropRead(recordsProvider);
    return deleted;
  }

  Plan _changed(Plan plan) {
    if (!_ref.mounted) return plan;
    _ref.dropRead(plansProvider);
    _ref.dropRead(planOccurrencesProvider);
    _ref.dropRead(remindersProvider);
    _ref.dropRead(plannedOccurrencesProvider);
    _ref.read(reminderScheduleRevisionProvider.notifier).bump();
    return plan;
  }
}

final planActionsProvider = Provider<PlanActions>(
  PlanActions.new,
  dependencies: [prudentRepositoryProvider],
);

/// Counts the changes that can make a device notification stale: an occurrence skipped, restored or
/// confirmed, a plan created, edited or deleted, a confirming record deleted (ADR-057).
///
/// It is a signal and nothing else. The notification pass watches it, so each bump re-runs the pass;
/// it lives here, beside what changes, so the code that makes a change does not import the
/// notification code that reacts to it.
class ReminderScheduleRevisionNotifier extends Notifier<int> {
  @override
  int build() => 0;

  void bump() => state++;
}

final reminderScheduleRevisionProvider = NotifierProvider<ReminderScheduleRevisionNotifier, int>(
  ReminderScheduleRevisionNotifier.new,
);

// ---------------------------------------------------------------------------------------------
// Budgets — read-only summary of one month in one currency (budgets.proto, ADR-044, ADR-045)
// ---------------------------------------------------------------------------------------------

@immutable
class BudgetSummaryParams {
  const BudgetSummaryParams({required this.month, required this.currency});

  /// `YYYY-MM`, as the endpoint takes it.
  final String month;
  final String currency;

  @override
  bool operator ==(Object other) =>
      other is BudgetSummaryParams && other.month == month && other.currency == currency;

  @override
  int get hashCode => Object.hash(month, currency);
}

/// Plan, actual, carry-over and remaining for every category budgeted in one month and currency.
///
/// Calculated by the server on every read, so this only fetches; nothing here can drift from the
/// ledger. [RecordsNotifier] invalidates it when a record that counts toward `actual` changes
/// (transfers and balance corrections are excluded by ADR-044, so they do not).
final budgetSummaryProvider =
    FutureProvider.autoDispose.family<SettledFigures<BudgetSummaryResponse>, BudgetSummaryParams>((
      ref,
      params,
    ) async {
      final repository = ref.watch(prudentRepositoryProvider);
      final result = await repository.getBudgetSummary(
        month: params.month,
        currency: params.currency,
      );
      return result.fold((response) => response, (error) => throw error);
    }, dependencies: [prudentRepositoryProvider]);

@immutable
class BudgetResetsParams {
  const BudgetResetsParams({required this.categoryId, required this.currency});

  final String categoryId;
  final String currency;

  @override
  bool operator ==(Object other) =>
      other is BudgetResetsParams && other.categoryId == categoryId && other.currency == currency;

  @override
  int get hashCode => Object.hash(categoryId, currency);
}

/// Every budget the person has set, in any month and currency: what the getting-started guide reads
/// to know whether there is one, and which categories this month already has.
final budgetsProvider = FutureProvider.autoDispose<List<Budget>>((ref) async {
  final result = await ref.watch(prudentRepositoryProvider).listBudgets();
  return result.fold((response) => response.budgets, (error) => throw error);
}, dependencies: [prudentRepositoryProvider]);

/// One category's carry-over resets in one currency, newest first, revoked entries included
/// (ADR-046). Read only to find the entry a person is about to take back: the summary names the
/// month of the reset that bounds a figure, never its id.
final budgetResetsProvider = FutureProvider.autoDispose
    .family<List<BudgetCarryOverReset>, BudgetResetsParams>((ref, params) async {
      final repository = ref.watch(prudentRepositoryProvider);
      final result = await repository.listBudgetCarryOverResets(
        categoryId: params.categoryId,
        currency: params.currency,
      );
      return result.fold((response) => response.resets, (error) => throw error);
    }, dependencies: [prudentRepositoryProvider]);

// ---------------------------------------------------------------------------------------------
// Goals and their envelopes — money set aside, never a transaction (goals.proto,
// goal_allocations.proto, ADR-049..ADR-052)
// ---------------------------------------------------------------------------------------------

/// Every goal the user has, in creation order — active, completed and archived alike, because a
/// goal is retired and never deleted (ADR-049); the goals screen splits them by state.
///
/// Every change here invalidates the calculated reads beside it: progress, envelopes and free money
/// are sums the server works out on each request (ADR-050, ADR-051, ADR-052), so the only way to
/// show the new figure is to ask again.
class GoalsNotifier extends AsyncNotifier<List<Goal>> {
  PrudentRepository get _repository => ref.read(prudentRepositoryProvider);

  @override
  Future<List<Goal>> build() async {
    final result = await _repository.listGoals();
    return result.fold((response) => response.goals, (error) => throw error);
  }

  Future<void> addGoal(CreateGoalRequest request) async {
    final result = await _repository.createGoal(request);
    _replace(result.fold((g) => g, (error) => throw error));
  }

  Future<void> editGoal(String id, UpdateGoalRequest request) async {
    final result = await _repository.updateGoal(id, request);
    _replace(result.fold((g) => g, (error) => throw error));
  }

  Future<void> completeGoal(String id) async {
    final result = await _repository.completeGoal(id);
    _replace(result.fold((g) => g, (error) => throw error));
  }

  Future<void> archiveGoal(String id) async {
    final result = await _repository.archiveGoal(id);
    _replace(result.fold((g) => g, (error) => throw error));
  }

  Future<void> reactivateGoal(String id) async {
    final result = await _repository.reactivateGoal(id);
    _replace(result.fold((g) => g, (error) => throw error));
  }

  /// Writes one envelope history entry (ADR-050). No goal row changes, but every figure read from
  /// the history does: the progress, the free money and the history of each goal it names.
  Future<void> recordAllocation(CreateGoalAllocationRequest request) async {
    final result = await _repository.createGoalAllocation(request);
    result.fold((_) => null, (error) => throw error);
    _invalidateFigures();
  }

  /// Reads the goals and every figure derived from them again, after a refused or unanswered
  /// change: what is on screen may no longer be what is stored (ADR-147).
  void reload() {
    ref.invalidateSelf();
    _invalidateFigures();
  }

  void _replace(Goal goal) {
    if (!ref.mounted) return;
    final current = state.value ?? const <Goal>[];
    state = AsyncValue.data(
      current.any((g) => g.id == goal.id)
          ? [
            for (final g in current)
              if (g.id == goal.id) goal else g,
          ]
          : [...current, goal],
    );
    _invalidateFigures();
  }

  void _invalidateFigures() {
    ref.dropRead(goalProgressProvider);
    ref.dropRead(goalFreeMoneyProvider);
    ref.dropRead(goalHistoryProvider);
  }
}

final goalsProvider = AsyncNotifierProvider<GoalsNotifier, List<Goal>>(
  GoalsNotifier.new,
  dependencies: [prudentRepositoryProvider],
);

/// The day progress guidance is calculated for, as `YYYY-MM-DD`. A goal carries no time zone, so
/// "today" is the client's to state (goals.proto `ListGoalProgressResponse`): the user's own date,
/// not the server's UTC one, decides whether a target date has passed and which month counts.
final goalProgressAsOfProvider = Provider<String>(
  (ref) => DateFormat('yyyy-MM-dd').format(DateTime.now()),
);

/// Allocated, remaining, percentage and contribution guidance per goal, keyed by goal id.
/// Calculated by the server on every read (ADR-052); this only fetches.
final goalProgressProvider = FutureProvider.autoDispose<SettledFigures<Map<String, GoalProgress>>>((
  ref,
) async {
  final repository = ref.watch(prudentRepositoryProvider);
  final result = await repository.getGoalProgress(asOf: ref.watch(goalProgressAsOfProvider));
  final answer = result.fold((r) => r, (error) => throw error);
  return SettledFigures({
    for (final progress in answer.value.goals) progress.goalId: progress,
  }, answer.leftOut);
}, dependencies: [prudentRepositoryProvider]);

/// Per currency: what the eligible accounts hold, what the envelopes hold, and the difference
/// (ADR-051). Calculated from account balances, so a record or account change invalidates it too.
final goalFreeMoneyProvider = FutureProvider.autoDispose<SettledFigures<List<CurrencyFreeMoney>>>((
  ref,
) async {
  final repository = ref.watch(prudentRepositoryProvider);
  final result = await repository.getFreeMoney();
  final answer = result.fold((response) => response, (error) => throw error);
  return SettledFigures(answer.value.currencies, answer.leftOut);
}, dependencies: [prudentRepositoryProvider]);

/// One goal's envelope history, newest first: the entries that put money into it or took money
/// out of it. Entries are never edited or deleted (ADR-050), so this list only ever grows.
final goalHistoryProvider = FutureProvider.autoDispose.family<List<GoalAllocation>, String>((
  ref,
  goalId,
) async {
  final repository = ref.watch(prudentRepositoryProvider);
  final result = await repository.listGoalAllocations(goalId: goalId);
  return result.fold((response) => response.allocations, (error) => throw error);
}, dependencies: [prudentRepositoryProvider]);

// ---------------------------------------------------------------------------------------------
// Everything read from the repository, dropped at once
// ---------------------------------------------------------------------------------------------

/// Drops every cached answer the screens read from [PrudentRepository], so each is read again the
/// next time it is watched: the lists, the calculated figures and what they leave out
/// (`SettledAccounts`, `SettledFigures`), and the reminder schedule. For a change the providers did
/// not make themselves — Prudent Local's store after a sync, a settled conflict or an integrity
/// action — where invalidating only some of them would leave a budget, a goal or a "leaves out N"
/// note older than the store (ADR-113, ADR-116).
///
/// [invalidate] is `ref.invalidate` of a widget or a provider. A provider added here later is one line;
/// a provider that reads the repository and is missing from this list stays stale.
void invalidateRepositoryReads(void Function(ProviderOrFamily provider) invalidate) {
  for (final provider in <ProviderOrFamily>[
    accountsProvider,
    recordsProvider,
    categoryRecordsProvider,
    categoriesProvider,
    settingsProvider,
    spendByCategoryProvider,
    spendByPeriodProvider,
    plannedOccurrencesProvider,
    plansProvider,
    planOccurrencesProvider,
    remindersProvider,
    budgetSummaryProvider,
    budgetsProvider,
    budgetResetsProvider,
    goalsProvider,
    goalProgressProvider,
    goalFreeMoneyProvider,
    goalHistoryProvider,
  ]) {
    invalidate(provider);
  }
}
