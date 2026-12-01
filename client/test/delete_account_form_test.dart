// Deleting an account together with all of its transactions (jlogicsoftware/prudent#201). What a
// green screen would hide is the guard: that cancelling or a wrong phrase sends nothing, that the
// accepted delete asks the server to delete the records too, and that a refusal stays on screen
// as a sentence in the person's language, never the error's own text (jlogicsoftware/prudent#322).
import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:prudent_ui/account/account_tile.dart';
import 'package:prudent_ui/account/delete_account_form.dart';
import 'package:prudent_proto/generated/prudent/v1/accounts.pb.dart';
import 'package:prudent_ui/l10n/generated/prudent_localizations.dart';
import 'package:prudent/server_prudent_repository.dart';
import 'package:prudent_ui/providers.dart';
import 'package:zen_transport/zen_transport.dart';
import 'package:zen_ui_widgets/zen_ui_widgets.dart';

import 'zen_fields.dart';

Finder _button(String label) =>
    find.byWidgetPredicate((widget) => widget is ZenButton && widget.label == label);

void main() {
  late List<http.Request> requests;
  late int deleteStatus;
  late String deleteBody;
  late bool deleteUnanswered;

  final account = Account(
    id: 'a',
    name: 'Bank',
    type: AccountType.ACCOUNT_TYPE_CARD,
    balances: [CurrencyBalance(currency: 'PLN')],
  );

  Future<void> pumpTile(WidgetTester tester, {Locale locale = const Locale('en')}) async {
    final client = ZenClient(
      baseUrl: 'https://example.test',
      format: ZenTransportFormat.json,
      httpClient: MockClient((request) async {
        requests.add(request);
        const headers = {'X-Zen-Transport': 'json'};
        if (request.method == 'DELETE') {
          if (deleteUnanswered) throw http.ClientException('Connection reset by peer');
          return http.Response(deleteBody, deleteStatus, headers: headers);
        }
        return http.Response(
          jsonEncode({
            'accounts': [
              {'id': 'a', 'name': 'Bank'},
            ],
            'records': <Object>[],
          }),
          200,
          headers: headers,
        );
      }),
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [prudentRepositoryProvider.overrideWithValue(ServerPrudentRepository(client: client))],
        child: MaterialApp(
          locale: locale,
          localizationsDelegates: [
            ...PrudentLocalizations.localizationsDelegates,
            ...GlobalMaterialLocalizations.delegates,
            zenWidgetsLocaleDelegate,
          ],
          supportedLocales: PrudentLocalizations.supportedLocales,
          home: Scaffold(body: AccountTile(account)),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> openFinalStep(
    WidgetTester tester, {
    Locale locale = const Locale('en'),
  }) async {
    tester.widget<ZenListItemActions>(find.byType(ZenListItemActions)).actions.last.onPressed!();
    await tester.pumpAndSettle();
    await tester.tap(_button(lookupPrudentLocalizations(locale).accountDeleteContinue));
    await tester.pumpAndSettle();
    expect(find.byType(DeleteAccountForm), findsOneWidget);
  }

  List<http.Request> deletes() => requests.where((r) => r.method == 'DELETE').toList();

  setUp(() {
    requests = [];
    deleteStatus = 204;
    deleteBody = '';
    deleteUnanswered = false;
  });

  testWidgets('cancelling either step deletes nothing', (tester) async {
    await pumpTile(tester);
    tester.widget<ZenListItemActions>(find.byType(ZenListItemActions)).actions.last.onPressed!();
    await tester.pumpAndSettle();
    await tester.tap(_button('Cancel'));
    await tester.pumpAndSettle();
    expect(find.byType(DeleteAccountForm), findsNothing);

    await openFinalStep(tester);
    await tester.tap(_button('Cancel'));
    await tester.pumpAndSettle();
    expect(find.byType(DeleteAccountForm), findsNothing);
    expect(deletes(), isEmpty);
  });

  testWidgets('the delete button stays off until the phrase is typed', (tester) async {
    await pumpTile(tester);
    await openFinalStep(tester);

    const action = 'Delete account and transactions';
    // The button and the form's title share the wording; the button is the ZenButton.
    expect(tester.widget<ZenButton>(_button(action)).onPressed, isNull);

    await tester.enterText(textInput('Type DELETE to confirm'), 'DELET');
    await tester.pump();
    expect(tester.widget<ZenButton>(_button(action)).onPressed, isNull);
    expect(deletes(), isEmpty);

    await tester.enterText(textInput('Type DELETE to confirm'), 'DELETE');
    await tester.pump();
    expect(tester.widget<ZenButton>(_button(action)).onPressed, isNotNull);
  });

  testWidgets('the confirmed delete asks the server to delete the records too', (tester) async {
    await pumpTile(tester);
    await openFinalStep(tester);

    await tester.enterText(textInput('Type DELETE to confirm'), 'DELETE');
    await tester.pump();
    await tester.tap(_button('Delete account and transactions'));
    await tester.pumpAndSettle();

    expect(deletes(), hasLength(1));
    expect(deletes().single.url.path, '/api/v1/accounts/a');
    expect(deletes().single.url.queryParameters['deleteRecords'], 'true');
    expect(find.byType(DeleteAccountForm), findsNothing);
  });

  /// Types the phrase and presses delete, in [locale].
  Future<void> confirmDelete(WidgetTester tester, Locale locale) async {
    final t = lookupPrudentLocalizations(locale);
    final phrase = t.accountDeletePhrase;
    await tester.enterText(textInput(t.accountDeletePhraseField(phrase)), phrase);
    await tester.pump();
    await tester.tap(_button(t.accountDeleteAction));
    await tester.pumpAndSettle();
  }

  // The server's message carries an id here, as a refusal of Prudent Local's store does: none of it
  // may reach the screen.
  const raw = 'This account still has plans. (3f2b8c1e-internal)';
  final refusals = <({
    String name,
    int status,
    String code,
    String Function(PrudentLocalizations) sentence,
  })>[
    (name: 'a plan', status: 409, code: 'conflict', sentence: (t) => t.accountDeleteHasPlans),
    (name: 'a gone account', status: 404, code: 'not_found', sentence: (t) => t.accountDeleteGone),
    (
      name: 'a server failure',
      status: 500,
      code: 'internal_error',
      sentence: (t) => t.accountDeleteFailed,
    ),
  ];

  for (final language in ['en', 'uk', 'pl']) {
    final locale = Locale(language);

    for (final refusal in refusals) {
      testWidgets('${refusal.name} is said in $language, never in the error\'s words', (
        tester,
      ) async {
        deleteStatus = refusal.status;
        deleteBody = jsonEncode({'code': refusal.code, 'message': raw});
        await pumpTile(tester, locale: locale);
        await openFinalStep(tester, locale: locale);
        await confirmDelete(tester, locale);

        expect(find.byType(DeleteAccountForm), findsOneWidget);
        expect(find.text(refusal.sentence(lookupPrudentLocalizations(locale))), findsOneWidget);
        expect(find.textContaining('3f2b8c1e'), findsNothing);
        expect(find.textContaining(raw), findsNothing);
      });
    }

    testWidgets('no answer is not said to have deleted nothing ($language)', (tester) async {
      deleteUnanswered = true;
      await pumpTile(tester, locale: locale);
      await openFinalStep(tester, locale: locale);
      await confirmDelete(tester, locale);

      expect(find.byType(DeleteAccountForm), findsOneWidget);
      expect(
        find.text(lookupPrudentLocalizations(locale).accountDeleteUnanswered),
        findsOneWidget,
      );
      expect(find.textContaining('Connection reset'), findsNothing);
    });
  }

  test('without the flag the repository still sends a plain delete', () async {
    final seen = <Uri>[];
    final client = ZenClient(
      baseUrl: 'https://example.test',
      format: ZenTransportFormat.json,
      httpClient: MockClient((request) async {
        seen.add(request.url);
        return http.Response('', 204, headers: const {'X-Zen-Transport': 'json'});
      }),
    );
    final repository = ServerPrudentRepository(client: client);
    await repository.deleteAccount('a');
    await repository.deleteAccount('b', deleteRecords: true);

    expect(seen[0].query, isEmpty);
    expect(seen[1].queryParameters, {'deleteRecords': 'true'});
  });
}
