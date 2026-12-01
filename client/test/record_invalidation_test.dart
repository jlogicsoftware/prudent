// A record moves figures the server calculates on every read (account balances, ADR-014, and the
// analytics totals), so a change to a record has to make what is on screen ask for them again.
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:prudent_proto/generated/prudent/v1/records.pb.dart';
import 'package:prudent/server_prudent_repository.dart';
import 'package:prudent_ui/providers.dart';
import 'package:zen_transport/zen_transport.dart';

const _accounts = '/api/v1/accounts';
const _byCategory = '/api/v1/analytics/spend-by-category';
const _byPeriod = '/api/v1/analytics/spend-by-period';

void main() {
  late ProviderContainer container;
  late List<String> reads;
  // Every request in order, writes included, and what the records list and a delete answer.
  late List<String> requests;
  late List<Map<String, String>> listed;
  late int deleteStatus;

  setUp(() {
    reads = [];
    requests = [];
    listed = [];
    deleteStatus = 200;
    final client = ZenClient(
      baseUrl: 'https://example.test',
      format: ZenTransportFormat.json,
      httpClient: MockClient((request) async {
        final path = request.url.path;
        requests.add('${request.method} $path');
        if (request.method == 'GET') reads.add(path);
        final Map<String, Object> body;
        if (path.endsWith('/confirm')) {
          body = {
            'occurrence': {'id': 'o'},
          };
        } else if (request.method != 'GET') {
          body = {'id': 'a', 'date': '2026-10-02'};
        } else if (path == '/api/v1/records') {
          body = {'records': listed};
        } else {
          body = {};
        }
        return http.Response(
          jsonEncode(body),
          request.method == 'DELETE' ? deleteStatus : 200,
          headers: {'X-Zen-Transport': 'json'},
        );
      }),
    );
    container = ProviderContainer(
      overrides: [
        prudentRepositoryProvider.overrideWithValue(
          ServerPrudentRepository(client: client),
        ),
      ],
    );
    addTearDown(container.dispose);
  });

  /// Keeps the balances and both analytics figures watched, as a screen showing them does, runs
  /// [change], and expects each of the three to have been read from the server once more.
  Future<void> expectRereadAfter(Future<void> Function() change) async {
    final byCategory = spendByCategoryProvider(
      const SpendByCategoryParams(currency: 'PLN', year: 2026, month: 10),
    );
    final byPeriod = spendByPeriodProvider(
      const SpendByPeriodParams(
        currency: 'PLN',
        granularity: 'MONTH',
        count: 12,
      ),
    );
    container
      ..listen(accountsProvider, (_, _) {})
      ..listen(byCategory, (_, _) {})
      ..listen(byPeriod, (_, _) {});
    await container.read(accountsProvider.future);
    await container.read(byCategory.future);
    await container.read(byPeriod.future);
    await container.read(recordsProvider.future);
    reads.clear();

    await change();
    await container.pump();
    await container.read(accountsProvider.future);
    await container.read(byCategory.future);
    await container.read(byPeriod.future);

    expect(reads, unorderedEquals([_accounts, _byCategory, _byPeriod]));
  }

  RecordsNotifier records() => container.read(recordsProvider.notifier);

  test('adding a record reads balances and analytics again', () async {
    await expectRereadAfter(() => records().addRecord(CreateRecordRequest()));
  });

  test('editing a record reads balances and analytics again', () async {
    await expectRereadAfter(
      () => records().editRecord('a', UpdateRecordRequest()),
    );
  });

  test('deleting a record reads balances and analytics again', () async {
    await expectRereadAfter(() => records().removeRecord('a'));
  });

  test('confirming an occurrence reads balances and analytics again', () async {
    await expectRereadAfter(() async {
      await container.read(occurrenceActionsProvider).confirm('o');
      // Confirming drops the records list too; read it so nothing is left half loaded.
      await container.read(recordsProvider.future);
      reads.remove('/api/v1/records');
    });
  });

  // Deleting that record reopens its occurrence (ADR-040), so it can be due or expected again.
  group('deleting the record a confirmation made', () {
    Future<void> readReminders() async {
      await container.read(remindersProvider.future);
      await container.read(plannedOccurrencesProvider.future);
    }

    setUp(() async {
      listed = [
        {'id': 'a', 'planOccurrenceId': 'o'},
      ];
      container
        ..listen(remindersProvider, (_, _) {})
        ..listen(plannedOccurrencesProvider, (_, _) {});
      await readReminders();
      await container.read(recordsProvider.future);
      requests.clear();
    });

    test('reads reminders and planned occurrences again, afterwards', () async {
      await records().removeRecord('a');
      await container.pump();
      await readReminders();

      expect(requests.first, 'DELETE /api/v1/records/a');
      expect(
        requests.skip(1),
        unorderedEquals([
          'GET /api/v1/reminders',
          'GET /api/v1/occurrences/overdue',
          'GET /api/v1/occurrences/upcoming',
        ]),
      );
    });

    test('reads nothing again when the server refuses', () async {
      deleteStatus = 409;
      await expectLater(records().removeRecord('a'), throwsA(anything));
      await container.pump();
      await readReminders();

      expect(requests, ['DELETE /api/v1/records/a']);
    });
  });
}
