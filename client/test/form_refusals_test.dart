// A refused or unanswered action says why in the person's language, never in the error's own words
// (ADR-147). The server's message is English, and Prudent Local's can name a record by its internal
// id, so every refusal here carries a message with such an id in it, and no part of it may reach the
// screen. Driven through the real PrudentRepository over a mock HTTP server.
//
// Prudent Local's own refusals, which carry a rule, are held to the real ledger in
// `local/prudent_local_client/test/form_refusal_test.dart`.
import 'dart:convert';
import 'dart:io';

import 'package:fixnum/fixnum.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:prudent/server_prudent_repository.dart';
import 'package:prudent_proto/generated/prudent/v1/accounts.pb.dart';
import 'package:prudent_proto/generated/prudent/v1/categories.pb.dart';
import 'package:prudent_proto/generated/prudent/v1/goal_allocations.pb.dart';
import 'package:prudent_proto/generated/prudent/v1/goals.pb.dart';
import 'package:prudent_proto/generated/prudent/v1/plans.pb.dart';
import 'package:prudent_ui/account/account_tile.dart';
import 'package:prudent_ui/account/correction_error.dart';
import 'package:prudent_ui/budget/budget_form.dart';
import 'package:prudent_ui/budget/budget_month.dart';
import 'package:prudent_ui/budget/budget_overview_screen.dart';
import 'package:prudent_ui/budget/budget_reset_form.dart';
import 'package:prudent_ui/budget/budget_revoke_reset_form.dart';
import 'package:prudent_ui/goal/goal_allocation_form.dart';
import 'package:prudent_ui/goal/goal_detail_screen.dart';
import 'package:prudent_ui/goal/goal_form.dart';
import 'package:prudent_ui/l10n/generated/prudent_localizations.dart';
import 'package:prudent_ui/privacy/erase_account_form.dart';
import 'package:prudent_ui/privacy/export_file_saver.dart';
import 'package:prudent_ui/privacy/privacy_screen.dart';
import 'package:prudent_ui/providers.dart';
import 'package:prudent_ui/reminder/occurrence_detail_screen.dart';
import 'package:prudent_ui/reminder/reminders_screen.dart';
import 'package:zen_transport/zen_transport.dart' show ZenClient, ZenTransportFormat;
import 'package:zen_ui_widgets/zen_ui_widgets.dart';

import 'zen_fields.dart';
import 'zen_platform_skip.dart';

const _headers = {'X-Zen-Transport': 'json'};

/// Part of every refusal's message, and of no sentence.
const _internalId = '3f2b8c1e-internal';
const _raw = 'An English refusal naming goals/$_internalId.';

typedef _Sentence = String Function(PrudentLocalizations t);

/// How the server fails the action under test: a status and wire code with [_raw] (or [message])
/// as its text, or no answer at all.
class _Failure {
  const _Failure(this.name, this.status, this.code, this.sentence, {this.message = _raw});

  const _Failure.unanswered(this.sentence)
    : name = 'no answer',
      status = 0,
      code = '',
      message = '';

  final String name;
  final int status;
  final String code;
  final String message;
  final _Sentence sentence;
}

Map<String, Object?> _goal(String id, String name) => {
  'id': id,
  'name': name,
  'currency': 'PLN',
  'targetAmountMinor': '500000',
  'status': 'GOAL_STATUS_ACTIVE',
};

final _occurrence = {
  'id': 'occ',
  'planId': 'plan',
  'occurrenceDate': '2026-11-20',
  'status': 'OCCURRENCE_STATUS_PLANNED',
  'title': 'Rent',
  'amountMinor': '-2000',
  'currency': 'PLN',
  'accountId': 'acc',
  'categoryId': 'cat',
};

Map<String, Object> _reads() => {
  '/api/v1/accounts': {
    'accounts': [
      {
        'id': 'acc',
        'name': 'Bank',
        'balances': [
          {'currency': 'PLN'},
        ],
      },
    ],
  },
  '/api/v1/settings': {'mainCurrency': 'PLN'},
  '/api/v1/categories': {
    'categories': [
      {'id': 'food', 'title': 'Food'},
    ],
  },
  '/api/v1/budgets/summary': {
    'currency': 'PLN',
    'items': [
      {'categoryId': 'food', 'planMinor': '30000', 'remainingMinor': '30000'},
    ],
  },
  '/api/v1/budget-carry-over-resets': {
    'resets': [
      {'id': 'live-reset', 'categoryId': 'food', 'month': '2026-11', 'currency': 'PLN'},
    ],
  },
  '/api/v1/goals': {
    'goals': [_goal('car', 'Car'), _goal('trip', 'Trip')],
  },
  '/api/v1/reminders': {
    'reminders': [
      {'occurrence': _occurrence, 'remindOn': '2026-11-20', 'leadDays': 2},
    ],
  },
};

void main() {
  late List<String> calls;

  Future<void> pump(WidgetTester tester, Locale locale, Widget home, _Failure failure) async {
    calls = [];
    tester.view
      ..physicalSize = const Size(800, 2000)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final client = ZenClient(
      baseUrl: 'https://example.test',
      format: ZenTransportFormat.json,
      httpClient: MockClient((request) async {
        final path = request.url.path;
        calls.add('${request.method} $path');
        // Every write fails, and so does the one read that is itself the action.
        if (request.method == 'GET' && path != '/api/v1/privacy/export') {
          return http.Response(jsonEncode(_reads()[path] ?? {}), 200, headers: _headers);
        }
        if (failure.status == 0) throw http.ClientException(_raw);
        return http.Response(
          jsonEncode({'code': failure.code, 'message': failure.message}),
          failure.status,
          headers: _headers,
        );
      }),
    );
    await tester.pumpWidget(
      ProviderScope(
        // A failed read is retried on a timer by default; nothing here waits for one.
        retry: (_, _) => null,
        overrides: [
          prudentRepositoryProvider.overrideWithValue(ServerPrudentRepository(client: client)),
          exportFileSaverProvider.overrideWithValue((name, bytes) async => true),
        ],
        child: MaterialApp(
          locale: locale,
          localizationsDelegates: [
            ...PrudentLocalizations.localizationsDelegates,
            ...GlobalMaterialLocalizations.delegates,
            zenWidgetsLocaleDelegate,
          ],
          supportedLocales: PrudentLocalizations.supportedLocales,
          home: home,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Finder button(String label) =>
      find.byWidgetPredicate((widget) => widget is ZenButton && widget.label == label);

  Future<void> press(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  /// One screen: how to open it, how to start its action, and every way the server can fail it.
  /// Each is driven in all three languages.
  void screen(
    String name, {
    required Widget Function() home,
    required Future<void> Function(WidgetTester tester, PrudentLocalizations t) act,
    required String request,
    required List<_Failure> failures,
  }) {
    group(name, () {
      for (final language in ['en', 'uk', 'pl']) {
        final locale = Locale(language);
        for (final failure in failures) {
          testWidgets('${failure.name} is said in $language, never in the error\'s words', (
            tester,
          ) async {
            if (skipWithoutZenPlatform()) return;
            final t = lookupPrudentLocalizations(locale);
            await pump(tester, locale, home(), failure);

            await act(tester, t);

            expect(calls, contains(request));
            expect(find.text(failure.sentence(t)), findsOneWidget);
            expect(find.textContaining(_internalId), findsNothing);
            if (failure.message.isNotEmpty) {
              expect(find.textContaining(failure.message), findsNothing);
            }
          });
        }
      }
    });
  }

  screen(
    'reconciling an account',
    home:
        () => Scaffold(
          body: AccountTile(
            Account(id: 'acc', name: 'Bank', balances: [CurrencyBalance(currency: 'PLN')]),
          ),
        ),
    act: (tester, t) async {
      tester.widget<ZenListItemActions>(find.byType(ZenListItemActions)).actions.first.onPressed!();
      await tester.pumpAndSettle();
      await tester.enterText(textInput(t.correctionsTrueBalanceField), '10');
      await press(tester, button(t.correctionsSave));
    },
    request: 'POST /api/v1/corrections',
    failures: [
      _Failure(
        'a balance already matched',
        400,
        'invalid',
        (t) => t.correctionsAlreadyBalanced,
        message: "Account 'Bank' already balances at 1000 PLN$correctionNothingToCorrectMessage",
      ),
      _Failure('another refusal', 400, 'invalid', (t) => t.correctionsRefused),
      _Failure('a server failure', 500, 'internal_error', (t) => t.correctionsFailed),
      _Failure.unanswered((t) => t.correctionsUnanswered),
    ],
  );

  for (final kind in <(GoalAllocationKind, String, _Sentence)>[
    (
      GoalAllocationKind.GOAL_ALLOCATION_KIND_ALLOCATE,
      'adding money',
      (t) => t.goalAllocateRefused,
    ),
    (
      GoalAllocationKind.GOAL_ALLOCATION_KIND_WITHDRAW,
      'withdrawing money',
      (t) => t.goalWithdrawRefused,
    ),
    (GoalAllocationKind.GOAL_ALLOCATION_KIND_MOVE, 'moving money', (t) => t.goalMoveRefused),
  ]) {
    screen(
      kind.$2,
      home:
          () => Scaffold(
            body: GoalAllocationForm(
              goal: Goal(id: 'car', name: 'Car', currency: 'PLN'),
              kind: kind.$1,
            ),
          ),
      act: (tester, t) async {
        if (kind.$1 == GoalAllocationKind.GOAL_ALLOCATION_KIND_MOVE) {
          final select = tester.widget<ZenSelect<Goal>>(find.byType(ZenSelect<Goal>));
          select.onChanged!(select.items.single);
          await tester.pumpAndSettle();
        }
        await tester.enterText(textInput('${t.goalAmountField} (PLN)'), '10');
        await press(tester, button(t.goalSave));
        expect(find.byType(GoalAllocationForm), findsOneWidget, reason: 'the form closed');
      },
      request: 'POST /api/v1/goal-allocations',
      failures: [
        _Failure('a conflict', 409, 'conflict', kind.$3),
        _Failure('an invalid entry', 400, 'invalid', (t) => t.goalAllocationInvalid),
        _Failure('a goal not found', 404, 'not_found', (t) => t.goalGone),
        _Failure('a server failure', 500, 'internal_error', (t) => t.goalAllocationFailed),
        _Failure.unanswered((t) => t.goalAllocationUnanswered),
      ],
    );
  }

  screen(
    'saving a goal',
    home:
        () => Scaffold(
          body: GoalForm(
            goal: Goal(
              id: 'car',
              name: 'Car',
              currency: 'PLN',
              targetAmountMinor: Int64(500000),
              status: GoalStatus.GOAL_STATUS_ACTIVE,
            ),
          ),
        ),
    act: (tester, t) async {
      await press(tester, button(t.goalSave));
      expect(find.byType(GoalForm), findsOneWidget, reason: 'the form closed');
    },
    request: 'PUT /api/v1/goals/car',
    failures: [
      _Failure('an archived goal', 409, 'conflict', (t) => t.goalSaveArchived),
      _Failure('invalid input', 400, 'invalid', (t) => t.goalSaveInvalid),
      _Failure('a goal not found', 404, 'not_found', (t) => t.goalGone),
      _Failure('a server failure', 500, 'internal_error', (t) => t.goalSaveFailed),
      _Failure.unanswered((t) => t.goalSaveUnanswered),
    ],
  );

  for (final action in <(String, String, _Sentence, _Sentence)>[
    ('archive', 'archiving a goal', (t) => t.goalActionArchive, (t) => t.goalArchiveRefused),
    ('complete', 'completing a goal', (t) => t.goalActionComplete, (t) => t.goalChangeRefused),
  ]) {
    screen(
      action.$2,
      home: () => const GoalDetailScreen(goalId: 'car'),
      act: (tester, t) async {
        await press(tester, find.byIcon(Icons.more_vert));
        await tester.tap(find.text(action.$3(t)));
        await tester.pumpAndSettle();
        // The goals are read again, so the screen shows what is stored.
        expect(calls.where((c) => c == 'GET /api/v1/goals'), hasLength(2));
      },
      request: 'POST /api/v1/goals/car/${action.$1}',
      failures: [
        _Failure('a conflict', 409, 'conflict', action.$4),
        _Failure('a goal not found', 404, 'not_found', (t) => t.goalGone),
        _Failure('a server failure', 500, 'internal_error', (t) => t.goalActionFailed),
        _Failure.unanswered((t) => t.goalChangeUnanswered),
      ],
    );
  }

  screen(
    'erasing the account',
    home: () => const Scaffold(body: EraseAccountForm()),
    act: (tester, t) async {
      await tester.enterText(textInput(t.privacyEraseEmailField), 'someone@else.example');
      await tester.pump();
      await press(tester, button(t.privacyEraseConfirm));
      expect(find.byType(EraseAccountForm), findsOneWidget);
    },
    request: 'POST /api/v1/privacy/erase',
    failures: [
      _Failure('another address', 400, 'invalid', (t) => t.privacyEraseWrongEmail),
      _Failure('a sign-in not deleted', 503, 'unavailable', (t) => t.privacyEraseUnavailable),
      _Failure('a server failure', 500, 'internal_error', (t) => t.privacyEraseFailed),
      _Failure.unanswered((t) => t.privacyEraseUnanswered),
    ],
  );

  for (final export in <(String, _Sentence)>[
    ('copying the data', (t) => t.privacyExportAction),
    ('saving the data to a file', (t) => t.privacyExportSaveAction),
  ]) {
    screen(
      export.$1,
      home: () => const PrivacyScreen(),
      act: (tester, t) => press(tester, button(export.$2(t))),
      request: 'GET /api/v1/privacy/export',
      failures: [
        _Failure('a server failure', 500, 'internal_error', (t) => t.privacyExportFailed),
        _Failure.unanswered((t) => t.privacyExportUnanswered),
      ],
    );
  }

  for (final action in <(String, String, String, _Sentence, _Sentence)>[
    (
      'confirm',
      'confirming a planned transaction',
      'OCCURRENCE_STATUS_PLANNED',
      (t) => t.occurrenceConfirm,
      (t) => t.occurrenceConfirmRefused,
    ),
    (
      'skip',
      'skipping a planned transaction',
      'OCCURRENCE_STATUS_PLANNED',
      (t) => t.occurrenceSkip,
      (t) => t.occurrenceChanged,
    ),
    (
      'restore',
      'restoring a planned transaction',
      'OCCURRENCE_STATUS_SKIPPED',
      (t) => t.occurrenceRestore,
      (t) => t.occurrenceChanged,
    ),
  ]) {
    screen(
      action.$2,
      home:
          () => OccurrenceDetailScreen(
            occurrence: PlanOccurrence()..mergeFromProto3Json({..._occurrence, 'status': action.$3}),
          ),
      // Not `pumpAndSettle`: the screen's button keeps spinning behind the refusal's dialog.
      act: (tester, t) async {
        await tester.tap(button(action.$4(t)));
        for (var i = 0; i < 5; i++) {
          await tester.pump(const Duration(milliseconds: 200));
        }
      },
      request: 'POST /api/v1/occurrences/occ/${action.$1}',
      failures: [
        _Failure('a conflict', 409, 'conflict', action.$5),
        // Only a confirmation writes anything the server can find invalid.
        if (action.$1 == 'confirm')
          _Failure('an invalid record', 400, 'invalid', (t) => t.occurrenceConfirmInvalid),
        _Failure('an occurrence not found', 404, 'not_found', (t) => t.occurrenceGone),
        _Failure('a server failure', 500, 'internal_error', (t) => t.occurrenceActionFailed),
        _Failure.unanswered((t) => t.occurrenceUnanswered),
      ],
    );
  }

  screen(
    'marking reminders read',
    home: () => const RemindersScreen(),
    act: (tester, t) => press(tester, iconButton(t.remindersMarkAllRead)),
    request: 'POST /api/v1/reminders/read-all',
    failures: [
      _Failure('an ended reminder', 409, 'conflict', (t) => t.reminderEnded),
      _Failure('a reminder not found', 404, 'not_found', (t) => t.reminderEnded),
      _Failure('a server failure', 500, 'internal_error', (t) => t.reminderActionFailed),
      _Failure.unanswered((t) => t.reminderUnanswered),
    ],
  );

  final food = Category(id: 'food', title: 'Food');
  final november = BudgetMonth(2026, 11);

  screen(
    'setting a budget',
    home:
        () => Scaffold(
          body: BudgetForm(
            month: november,
            currency: 'PLN',
            category: food,
            amountMinor: Int64(30000),
          ),
        ),
    act: (tester, t) async {
      await press(tester, button(t.budgetSave));
      expect(find.byType(BudgetForm), findsOneWidget, reason: 'the form closed');
    },
    request: 'PUT /api/v1/budgets/food/2026-11/PLN',
    failures: [
      _Failure('an archived category', 409, 'conflict', (t) => t.budgetSaveArchived),
      _Failure('invalid input', 400, 'invalid', (t) => t.budgetSaveInvalid),
      _Failure('a category not found', 404, 'not_found', (t) => t.budgetCategoryGone),
      _Failure('a server failure', 500, 'internal_error', (t) => t.budgetSaveFailed),
      _Failure.unanswered((t) => t.budgetSaveUnanswered),
    ],
  );

  screen(
    'removing a budget',
    home: () => const BudgetOverviewScreen(),
    act: (tester, t) async {
      await tester.tap(find.byTooltip(t.budgetActions));
      await tester.pumpAndSettle();
      await tester.tap(find.text(t.budgetActionRemove));
      await tester.pumpAndSettle();
      await tester.tap(button(t.budgetRemoveAction));
      await tester.pumpAndSettle();
    },
    request: 'DELETE /api/v1/budgets/food/${BudgetMonth.of(DateTime.now()).wire}/PLN',
    failures: [
      _Failure('no budget to remove', 404, 'not_found', (t) => t.budgetRemoveGone),
      _Failure('a conflict', 409, 'conflict', (t) => t.budgetChanged),
      _Failure('a server failure', 500, 'internal_error', (t) => t.budgetRemoveFailed),
      _Failure.unanswered((t) => t.budgetRemoveUnanswered),
    ],
  );

  screen(
    'resetting a carry-over',
    home:
        () => Scaffold(
          body: BudgetResetForm(
            category: food,
            month: november,
            currency: 'PLN',
            carryOverMinor: Int64(12500),
          ),
        ),
    act: (tester, t) async {
      await press(tester, button(t.budgetResetConfirm));
      expect(find.byType(BudgetResetForm), findsOneWidget, reason: 'the form closed');
    },
    request: 'POST /api/v1/budget-carry-over-resets',
    failures: [
      _Failure('a reset already in effect', 409, 'conflict', (t) => t.budgetResetAlready),
      _Failure('an invalid note', 400, 'invalid', (t) => t.budgetResetInvalid),
      _Failure('a category not found', 404, 'not_found', (t) => t.budgetCategoryGone),
      _Failure('a server failure', 500, 'internal_error', (t) => t.budgetResetFailed),
      _Failure.unanswered((t) => t.budgetResetUnanswered),
    ],
  );

  screen(
    'taking a carry-over reset back',
    home:
        () => Scaffold(
          body: BudgetRevokeResetForm(category: food, resetMonth: '2026-11', currency: 'PLN'),
        ),
    act: (tester, t) async {
      await press(tester, button(t.budgetRevokeConfirm));
      expect(find.byType(BudgetRevokeResetForm), findsOneWidget, reason: 'the form closed');
    },
    request: 'POST /api/v1/budget-carry-over-resets/live-reset/revoke',
    failures: [
      _Failure('a reset already taken back', 409, 'conflict', (t) => t.budgetRevokeAlready),
      _Failure('a reset not found', 404, 'not_found', (t) => t.budgetRevokeGone),
      _Failure('a server failure', 500, 'internal_error', (t) => t.budgetRevokeFailed),
      _Failure.unanswered((t) => t.budgetRevokeUnanswered),
    ],
  );

  test('the message the reconcile dialog recognises is the one the server sends', () {
    final source = File(
      '../server/src/main/java/prudent/record/CorrectionResource.java',
    ).readAsStringSync().replaceAll(RegExp(r'"\s*\+\s*\n\s*"'), '');

    expect(source, contains('$correctionNothingToCorrectMessage"'));
  });
}
