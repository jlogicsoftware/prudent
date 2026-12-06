// Empty lists offer the action that fills them, an unfinished import is not discarded in one tap,
// and a record form with no account or no category says which is missing.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:prudent_proto/generated/prudent/v1/accounts.pb.dart';
import 'package:prudent_proto/generated/prudent/v1/categories.pb.dart';
import 'package:prudent_proto/generated/prudent/v1/imports.pb.dart';
import 'package:prudent_ui/account/account_list.dart';
import 'package:prudent_ui/account/account_new.dart';
import 'package:prudent_ui/category/categories_screen.dart';
import 'package:prudent_ui/category/new_category.dart';
import 'package:prudent_ui/empty_state_view.dart';
import 'package:prudent_ui/imports/import_providers.dart';
import 'package:prudent_ui/imports/open_import_sessions.dart';
import 'package:prudent_ui/l10n/generated/prudent_localizations.dart';
import 'package:prudent_ui/prudent_repository.dart';
import 'package:prudent_ui/providers.dart';
import 'package:prudent_ui/record/new_record.dart';
import 'package:zen_core/zen_core.dart';
import 'package:zen_ui_widgets/zen_ui_widgets.dart';

class _Accounts extends AccountsNotifier {
  _Accounts(this._accounts);
  final List<Account> _accounts;

  @override
  Future<List<Account>> build() async => _accounts;
}

class _Categories extends CategoriesNotifier {
  _Categories(this._categories);
  final List<Category> _categories;

  @override
  Future<List<Category>> build() async => _categories;
}

class _Repository implements PrudentRepository {
  final discarded = <String>[];

  @override
  Future<ZenResult<ImportSession>> discardImportSession(String id) async {
    discarded.add(id);
    return ZenResult.ok(ImportSession(id: id));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError('${invocation.memberName}');
}

Future<void> _pump(
  WidgetTester tester,
  Widget home, {
  List<Account> accounts = const [],
  List<Category> categories = const [],
  List<Override> overrides = const [],
}) async {
  tester.view.physicalSize = const Size(800, 2000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        accountsProvider.overrideWith(() => _Accounts(accounts)),
        categoriesProvider.overrideWith(() => _Categories(categories)),
        ...overrides,
      ],
      child: MaterialApp(
        localizationsDelegates: [
          ...PrudentLocalizations.localizationsDelegates,
          ...GlobalMaterialLocalizations.delegates,
          zenWidgetsLocaleDelegate,
        ],
        supportedLocales: PrudentLocalizations.supportedLocales,
        home: Scaffold(body: home),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  group('an empty list offers the action that fills it', () {
    testWidgets('no accounts: the list says so and opens the add-account form', (tester) async {
      await _pump(tester, const AccountList());

      expect(find.text('No accounts added yet.'), findsOneWidget);
      await tester.tap(find.widgetWithText(ZenButton, 'Add account'));
      await tester.pumpAndSettle();
      expect(find.byType(AccountNew), findsOneWidget);
    });

    testWidgets('no categories: the page says so and opens the add-category form', (tester) async {
      await _pump(tester, const CategoriesScreen());

      expect(find.text('No categories added yet.'), findsOneWidget);
      await tester.tap(find.widgetWithText(ZenButton, 'Add category'));
      await tester.pumpAndSettle();
      expect(find.byType(NewCategory), findsOneWidget);
    });

    testWidgets('the view carries its message and its button', (tester) async {
      var pressed = 0;
      await _pump(
        tester,
        EmptyStateView(message: 'Nothing here.', actionLabel: 'Do it', onAction: () => pressed++),
      );

      await tester.tap(find.widgetWithText(ZenButton, 'Do it'));
      expect(pressed, 1);
      expect(find.text('Nothing here.'), findsOneWidget);
    });
  });

  group('an unfinished import', () {
    Future<_Repository> open(WidgetTester tester) async {
      final repository = _Repository();
      await _pump(
        tester,
        OpenImportSessions(onContinue: (_) {}),
        overrides: [
          prudentRepositoryProvider.overrideWithValue(repository),
          openImportSessionsProvider.overrideWith((ref) async => [ImportSession(id: 's1')]),
        ],
      );
      return repository;
    }

    testWidgets('is not discarded before the person confirms', (tester) async {
      final repository = await open(tester);

      await tester.tap(find.widgetWithText(ZenButton, 'Discard import'));
      await tester.pumpAndSettle();
      expect(find.text('Discard this import?'), findsOneWidget);
      expect(repository.discarded, isEmpty);

      await tester.tap(find.widgetWithText(ZenButton, 'Cancel'));
      await tester.pumpAndSettle();
      expect(repository.discarded, isEmpty);
    });

    testWidgets('is discarded once the person confirms', (tester) async {
      final repository = await open(tester);

      await tester.tap(find.widgetWithText(ZenButton, 'Discard import'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(of: find.byType(AlertDialog), matching: find.widgetWithText(ZenButton, 'Discard import')),
      );
      await tester.pumpAndSettle();
      expect(repository.discarded, ['s1']);
    });
  });

  group('the record form with nothing to choose from', () {
    Future<void> save(WidgetTester tester, {required List<Account> accounts, required List<Category> categories}) async {
      await _pump(
        tester,
        NewRecord(
          onSave:
              ({
                required title,
                required amountInput,
                required date,
                required categoryId,
                required accountId,
                required currency,
                required payee,
                required note,
              }) {},
        ),
        accounts: accounts,
        categories: categories,
      );
      await tester.tap(find.text('Save expense'));
      await tester.pumpAndSettle();
    }

    testWidgets('names the missing account', (tester) async {
      await save(tester, accounts: const [], categories: [Category(id: 'food', title: 'Food')]);
      expect(find.text('There is no account to record this in. Add an account first.'), findsOneWidget);
    });

    testWidgets('names the missing category', (tester) async {
      await save(
        tester,
        accounts: [
          Account(id: 'a', name: 'Bank', balances: [CurrencyBalance(currency: 'EUR')]),
        ],
        categories: const [],
      );
      expect(find.text('There is no category to file this under. Add a category first.'), findsOneWidget);
    });
  });
}
