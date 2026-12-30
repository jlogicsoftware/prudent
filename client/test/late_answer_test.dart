// A request can be answered after the scope it was sent from is gone, because the person who sent it
// signed out (ADR-197). Every change a screen can ask for ends quietly then: the server did it, and
// touching a disposed provider would throw, which is an error report for something that succeeded.
import 'dart:async';
import 'dart:typed_data';

import 'package:fixnum/fixnum.dart';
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
import 'package:prudent_proto/generated/prudent/v1/records.pb.dart';
import 'package:prudent_proto/generated/prudent/v1/settings.pb.dart';
import 'package:prudent_ui/budget/budget_actions.dart';
import 'package:prudent_ui/imports/import_providers.dart';
import 'package:prudent_ui/privacy/privacy_actions.dart';
import 'package:prudent_ui/providers.dart';
import 'package:zen_transport/zen_transport.dart';

void main() {
  final writes = <String, Future<Object?> Function(ProviderContainer)>{
    'add a record': (c) => c.read(recordsProvider.notifier).addRecord(CreateRecordRequest()),
    'edit a record': (c) => c.read(recordsProvider.notifier).editRecord('r', UpdateRecordRequest()),
    'delete a record': (c) => c.read(recordsProvider.notifier).removeRecord('r'),
    'add a transfer': (c) => c.read(recordsProvider.notifier).addTransfer(CreateTransferRequest()),
    'delete a transfer': (c) => c.read(recordsProvider.notifier).removeTransfer('t'),
    'add a correction':
        (c) => c.read(recordsProvider.notifier).addCorrection(CreateCorrectionRequest()),
    'delete a correction': (c) => c.read(recordsProvider.notifier).removeCorrection('r'),
    'add an account': (c) => c.read(accountsProvider.notifier).addAccount(CreateAccountRequest()),
    'edit an account':
        (c) => c.read(accountsProvider.notifier).editAccount('a', UpdateAccountRequest()),
    'delete an account with its records':
        (c) => c.read(accountsProvider.notifier).removeAccount('a', deleteRecords: true),
    'add a category':
        (c) => c.read(categoriesProvider.notifier).addCategory(CreateCategoryRequest()),
    'edit a category':
        (c) => c.read(categoriesProvider.notifier).editCategory('c', UpdateCategoryRequest()),
    'delete a category': (c) => c.read(categoriesProvider.notifier).removeCategory('c'),
    'change the settings':
        (c) => c.read(settingsProvider.notifier).updateSettings(UpdateSettingsRequest()),
    'mark a reminder read': (c) => c.read(remindersProvider.notifier).markRead('o'),
    'mark a reminder unread': (c) => c.read(remindersProvider.notifier).markUnread('o'),
    'mark every reminder read': (c) => c.read(remindersProvider.notifier).markAllRead(),
    'add a goal': (c) => c.read(goalsProvider.notifier).addGoal(CreateGoalRequest()),
    'edit a goal': (c) => c.read(goalsProvider.notifier).editGoal('g', UpdateGoalRequest()),
    'complete a goal': (c) => c.read(goalsProvider.notifier).completeGoal('g'),
    'archive a goal': (c) => c.read(goalsProvider.notifier).archiveGoal('g'),
    'reactivate a goal': (c) => c.read(goalsProvider.notifier).reactivateGoal('g'),
    'set money aside':
        (c) => c.read(goalsProvider.notifier).recordAllocation(CreateGoalAllocationRequest()),
    'skip an occurrence': (c) => c.read(occurrenceActionsProvider).skip('o'),
    'restore an occurrence': (c) => c.read(occurrenceActionsProvider).restore('o'),
    'confirm an occurrence': (c) => c.read(occurrenceActionsProvider).confirm('o'),
    'add a plan': (c) => c.read(planActionsProvider).create(CreatePlanRequest()),
    'edit a plan': (c) => c.read(planActionsProvider).update('p', UpdatePlanRequest()),
    'delete a plan': (c) => c.read(planActionsProvider).delete('p'),
    'set a budget':
        (c) => c
            .read(budgetActionsProvider)
            .set(categoryId: 'c', month: '2026-10', currency: 'PLN', amountMinor: Int64(1)),
    'start an import':
        (c) => c.read(importStarterProvider).start(bytes: Uint8List(0), accountId: 'a'),
    'move an import to another account':
        (c) => c.read(importReviewProvider('s').notifier).changeDestination('a'),
    'decide an imported row':
        (c) => c.read(importReviewProvider('s').notifier).decideRow(1, note: 'n'),
    'set the import defaults':
        (c) => c.read(importReviewProvider('s').notifier).setDefaults(expenseCategoryId: 'c'),
    'commit an import': (c) => c.read(importReviewProvider('s').notifier).commit(),
    'discard an import': (c) => c.read(importReviewProvider('s').notifier).discard(),
    'erase everything': (c) => c.read(privacyActionsProvider).erase('alice@example.com'),
  };

  for (final MapEntry(key: name, value: write) in writes.entries) {
    test('$name, answered after the person left', () async {
      final asked = Completer<void>();
      final answer = Completer<void>();
      final client = ZenClient(
        baseUrl: 'https://example.test',
        format: ZenTransportFormat.json,
        httpClient: MockClient((request) async {
          if (request.method != 'GET') {
            asked.complete();
            await answer.future;
          }
          return http.Response('{}', 200, headers: {'X-Zen-Transport': 'json'});
        }),
      );
      // The app's own arrangement: what the person reads is in a scope below the app's.
      final app = ProviderContainer(
        overrides: [
          prudentRepositoryProvider.overrideWithValue(ServerPrudentRepository(client: client)),
        ],
      );
      addTearDown(app.dispose);
      final person = ProviderContainer(
        parent: app,
        overrides: [prudentRepositoryProvider.overrideWithValue(app.read(prudentRepositoryProvider))],
      );
      // The review works on a session already loaded, and is dropped when nothing listens to it.
      person.listen(importReviewProvider('s'), (_, _) {});
      await person.read(importReviewProvider('s').future);

      final written = write(person);
      await asked.future;
      person.dispose();
      answer.complete();

      await expectLater(written, completes);
    });
  }
}
