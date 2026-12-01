import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:prudent/server_prudent_repository.dart';
import 'package:prudent_ui/home_shell.dart';
import 'package:prudent_ui/l10n/generated/prudent_localizations.dart';
import 'package:prudent_ui/notification/notification_providers.dart';
import 'package:prudent_ui/notification/reminder_notification_outcome.dart';
import 'package:prudent_ui/providers.dart';
import 'package:prudent_ui/record/records_screen.dart';
import 'package:zen_transport/zen_transport.dart';
import 'package:zen_ui_navigation/zen_ui_navigation.dart';
import 'package:zen_ui_widgets/zen_ui_widgets.dart';

/// Deleting from the records list, through the real screen and repository, against a server that
/// answers as ours does: `DELETE /api/v1/records/{id}` refuses (409) a transfer leg and a balance
/// correction, which each have a route of their own.
void main() {
  const ordinary = {'id': 'r1', 'title': 'Coffee', 'date': '2026-10-04'};
  const correction = {
    'id': 'c1',
    'title': 'Reconciled',
    'date': '2026-10-03',
    'isCorrection': true,
  };
  const outgoing = {
    'id': 'l1',
    'title': 'To savings',
    'date': '2026-10-02',
    'transferId': 't1',
  };
  const incoming = {
    'id': 'l2',
    'title': 'From checking',
    'date': '2026-10-01',
    'transferId': 't1',
  };

  late List<String> writes;
  // When set, every DELETE answers this status with a ZenError, whatever the route.
  int? deleteFailure;
  // The same for every POST, which here is the Undo re-creating a record.
  int? createFailure;

  setUp(() {
    writes = [];
    deleteFailure = null;
    createFailure = null;
  });

  http.Response json(Object body, int status) => http.Response(
    jsonEncode(body),
    status,
    headers: {'X-Zen-Transport': 'json'},
  );

  Future<http.Response> server(http.Request request) async {
    final path = request.url.path;
    if (request.method == 'GET') {
      return path == '/api/v1/records'
          ? json({
            'records': [ordinary, correction, outgoing, incoming],
          }, 200)
          : json(<String, Object>{}, 200);
    }
    writes.add('${request.method} $path');
    if (request.method == 'DELETE') {
      final failure = deleteFailure;
      if (failure != null) {
        return json({'code': 'unavailable', 'message': 'server text'}, failure);
      }
      const own = ['c1', 'l1', 'l2'];
      if (own.any((id) => path == '/api/v1/records/$id')) {
        return json({'code': 'conflict', 'message': 'server text'}, 409);
      }
      return http.Response('', 204);
    }
    final failure = createFailure;
    if (failure != null) {
      return json({'code': 'conflict', 'message': 'server text'}, failure);
    }
    return json(ordinary, 201);
  }

  Future<void> pumpScreen(
    WidgetTester tester, {
    Widget home = const RecordsScreen(),
  }) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          prudentRepositoryProvider.overrideWithValue(
            ServerPrudentRepository(
              client: ZenClient(
                baseUrl: 'https://example.test',
                format: ZenTransportFormat.json,
                httpClient: MockClient(server),
              ),
            ),
          ),
          reminderNotificationSyncProvider.overrideWith(
            (ref) async => const ReminderNotificationResult(
              ReminderNotificationOutcome.unsupported,
            ),
          ),
        ],
        child: MaterialApp(
          localizationsDelegates: [
            ...PrudentLocalizations.localizationsDelegates,
            ...GlobalMaterialLocalizations.delegates,
            zenWidgetsLocaleDelegate,
            navigationLocaleDelegate,
          ],
          supportedLocales: PrudentLocalizations.supportedLocales,
          home: home,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  // The actions are reached differently on each platform (records_list_test covers that), so
  // these tests run a row's action directly.
  List<ZenListItemAction> actionsOf(WidgetTester tester, String title) =>
      tester
          .widget<ZenListItemActions>(
            find.ancestor(
              of: find.text(title),
              matching: find.byType(ZenListItemActions),
            ),
          )
          .actions;

  Future<void> delete(WidgetTester tester, String title) async {
    final action = actionsOf(tester, title).singleWhere(
      (a) => a.variant == ZenListItemActionVariant.destructive,
    );
    action.onPressed!();
    await tester.pumpAndSettle();
    await tester.tap(
      find
          .descendant(
            of: find.byType(AlertDialog),
            matching: find.byType(ZenButton),
          )
          .last,
    );
    await tester.pumpAndSettle();
  }

  // Each platform's layout offers the destinations differently, so the choice is made on the
  // navigation itself.
  Future<void> chooseTab(WidgetTester tester, String id) async {
    final navigation = tester.widget<ZenNavigation>(find.byType(ZenNavigation));
    navigation.onItemSelected(
      navigation.items.indexWhere((item) => item.id == id),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('a correction and a transfer leg offer delete but no edit', (
    tester,
  ) async {
    await pumpScreen(tester);

    List<String> labels(String title) => [
      for (final a in actionsOf(tester, title)) a.label,
    ];
    expect(labels('Coffee'), ['Edit record', 'Delete record']);
    expect(labels('Reconciled'), ['Delete correction']);
    expect(labels('To savings'), ['Delete transfer']);
    expect(labels('From checking'), ['Delete transfer']);
  });

  testWidgets('deleting a correction uses its own route and offers no undo', (
    tester,
  ) async {
    await pumpScreen(tester);

    await delete(tester, 'Reconciled');

    expect(writes, ['DELETE /api/v1/corrections/c1']);
    expect(find.text('Reconciled'), findsNothing);
    expect(find.text('Correction deleted.'), findsOneWidget);
    expect(find.text('Undo'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('deleting a transfer leg deletes the whole transfer', (
    tester,
  ) async {
    await pumpScreen(tester);

    await delete(tester, 'From checking');

    expect(writes, ['DELETE /api/v1/transfers/t1']);
    expect(find.text('To savings'), findsNothing);
    expect(find.text('From checking'), findsNothing);
    expect(find.text('Transfer deleted.'), findsOneWidget);
    expect(find.text('Undo'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('deleting an ordinary record says so and offers undo', (
    tester,
  ) async {
    await pumpScreen(tester);

    await delete(tester, 'Coffee');

    expect(writes, ['DELETE /api/v1/records/r1']);
    expect(find.text('Coffee'), findsNothing);
    expect(find.text('Record deleted.'), findsOneWidget);

    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();

    expect(writes.last, 'POST /api/v1/records');
    expect(find.text('Coffee'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final title in ['Coffee', 'Reconciled', 'To savings']) {
    testWidgets('a refused delete of "$title" never shows success', (
      tester,
    ) async {
      deleteFailure = 503;
      await pumpScreen(tester);

      await delete(tester, title);

      expect(writes, hasLength(1));
      expect(find.text(title), findsOneWidget);
      expect(find.text('Could not delete. Please try again.'), findsOneWidget);
      expect(find.textContaining('deleted.'), findsNothing);
      expect(find.text('Undo'), findsNothing);
      expect(find.textContaining('server text'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('a refused undo says the record was not restored', (
    tester,
  ) async {
    createFailure = 409;
    await pumpScreen(tester);
    await delete(tester, 'Coffee');

    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();

    expect(writes.last, 'POST /api/v1/records');
    expect(find.text('Coffee'), findsNothing);
    expect(find.text('Could not restore the record.'), findsOneWidget);
    expect(find.textContaining('server text'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  // The message outlives the records screen: choosing another tab disposes the screen while
  // Undo is still on offer.
  testWidgets('a refused undo is reported after leaving the records tab', (
    tester,
  ) async {
    createFailure = 409;
    await pumpScreen(tester, home: const HomeShell());
    await chooseTab(tester, 'records');
    await delete(tester, 'Coffee');

    await chooseTab(tester, 'analytics');
    expect(find.byType(RecordsScreen), findsNothing);
    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();

    expect(writes.last, 'POST /api/v1/records');
    expect(find.text('Could not restore the record.'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
