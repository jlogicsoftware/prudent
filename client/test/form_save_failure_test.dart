// A form that saves through the network stays open when the save fails, and says so in a
// sentence of its own (ADR-147): it used to close first and drop the error. A form closes only
// once its save has succeeded.
import 'dart:async';

import 'package:fixnum/fixnum.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:prudent_proto/generated/prudent/v1/accounts.pb.dart';
import 'package:prudent_proto/generated/prudent/v1/categories.pb.dart';
import 'package:prudent_ui/category/new_category.dart';
import 'package:prudent_ui/l10n/generated/prudent_localizations.dart';
import 'package:prudent_ui/providers.dart';
import 'package:prudent_ui/record/new_record.dart';
import 'package:prudent_ui/record/new_transfer.dart';
import 'package:zen_core/zen_core.dart';
import 'package:zen_ui_widgets/zen_ui_widgets.dart';

import 'zen_fields.dart';

const _recordFailed = 'The record could not be saved. Check your records before you try again.';

final _accounts = [
  Account(
    id: 'bank',
    name: 'Bank',
    balances: [CurrencyBalance(currency: 'EUR', amountMinor: Int64(1000))],
  ),
  Account(id: 'cash', name: 'Cash', balances: [CurrencyBalance(currency: 'PLN')]),
];

class _Accounts extends AccountsNotifier {
  @override
  Future<List<Account>> build() async => _accounts;
}

class _Categories extends CategoriesNotifier {
  @override
  Future<List<Category>> build() async => [Category(id: 'food', title: 'Food')];
}

/// Opens [form] as a page above a home page, so a `Navigator.pop` is visible as the form
/// disappearing, and returns once the form is on screen.
Future<void> _open(WidgetTester tester, Widget form) async {
  tester.view.physicalSize = const Size(800, 2400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final container = ProviderContainer(
    overrides: [
      accountsProvider.overrideWith(_Accounts.new),
      categoriesProvider.overrideWith(_Categories.new),
    ],
  );
  addTearDown(container.dispose);
  await container.read(accountsProvider.future);
  await container.read(categoriesProvider.future);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        localizationsDelegates: [
          ...PrudentLocalizations.localizationsDelegates,
          ...GlobalMaterialLocalizations.delegates,
          zenWidgetsLocaleDelegate,
        ],
        supportedLocales: PrudentLocalizations.supportedLocales,
        home: Builder(
          builder:
              (context) => Scaffold(
                body: TextButton(
                  onPressed:
                      () => Navigator.of(context).push(
                        MaterialPageRoute<void>(builder: (_) => Scaffold(body: form)),
                      ),
                  child: const Text('open form'),
                ),
              ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open form'));
  await tester.pumpAndSettle();
}

void main() {
  group('NewRecord', () {
    Future<void> fill(WidgetTester tester) async {
      await tester.enterText(textInput('Title'), 'Lunch');
      await tester.enterText(textInput('Amount'), '12,5');
      await pickDate(tester, find.text('Select a date'));
    }

    testWidgets('a failed save keeps the form open and says so', (tester) async {
      await _open(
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
              }) async => throw const ZenUnknownError('private detail'),
        ),
      );
      await fill(tester);
      await tester.tap(find.text('Save expense'));
      await tester.pumpAndSettle();

      expect(find.byType(NewRecord), findsOneWidget);
      expect(find.text(_recordFailed), findsOneWidget);
      expect(find.textContaining('private detail'), findsNothing);
      // The button is usable again, so the person can try once more.
      expect(find.text('Save expense'), findsOneWidget);
    });

    testWidgets('the sentence is a live region, so a screen reader announces it', (tester) async {
      final handle = tester.ensureSemantics();
      await _open(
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
              }) async => throw StateError('x'),
        ),
      );
      await fill(tester);
      await tester.tap(find.text('Save expense'));
      await tester.pumpAndSettle();

      final node = tester.getSemantics(find.text(_recordFailed));
      // ignore: deprecated_member_use
      expect(node.flagsCollection.isLiveRegion, isTrue);
      handle.dispose();
    });

    testWidgets('a successful save closes the form only after it has finished', (tester) async {
      final release = Completer<void>();
      await _open(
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
              }) => release.future,
        ),
      );
      await fill(tester);
      await tester.tap(find.text('Save expense'));
      await tester.pump();

      expect(find.byType(NewRecord), findsOneWidget, reason: 'still saving');

      release.complete();
      await tester.pumpAndSettle();
      expect(find.byType(NewRecord), findsNothing);
    });
  });

  group('NewTransfer', () {
    testWidgets('a failed save keeps the form open and says so', (tester) async {
      await _open(
        tester,
        NewTransfer(
          onSave:
              ({
                required title,
                required fromAmountInput,
                required fromCurrency,
                required toAmountInput,
                required toCurrency,
                required date,
                required fromAccountId,
                required toAccountId,
              }) async => throw const ZenUnknownError('private detail'),
        ),
      );
      await tester.enterText(textInput('Amount sent'), '10');
      await tester.enterText(textInput('Amount received'), '42,5');
      await pickDate(tester, find.text('Select a date'));
      await tester.tap(find.text('Transfer'));
      await tester.pumpAndSettle();

      expect(find.byType(NewTransfer), findsOneWidget);
      expect(
        find.text('The transfer could not be saved. Check your records before you try again.'),
        findsOneWidget,
      );
      expect(find.textContaining('private detail'), findsNothing);
    });
  });

  group('NewCategory', () {
    testWidgets('a failed save keeps the form open and says so', (tester) async {
      await _open(
        tester,
        NewCategory(
          onSave:
              ({
                required title,
                required iconKey,
                required description,
                required colorArgb,
                required kind,
              }) async => throw const ZenUnknownError('private detail'),
        ),
      );
      await tester.enterText(textInput('Title'), 'Rent');
      await tester.tap(find.widgetWithText(ZenButton, 'Save category'));
      await tester.pumpAndSettle();

      expect(find.byType(NewCategory), findsOneWidget);
      expect(
        find.text('The category could not be saved. Check your categories before you try again.'),
        findsOneWidget,
      );
      expect(find.textContaining('private detail'), findsNothing);
    });

    testWidgets('a synchronous callback still closes the form', (tester) async {
      await _open(
        tester,
        NewCategory(
          onSave:
              ({
                required title,
                required iconKey,
                required description,
                required colorArgb,
                required kind,
              }) {},
        ),
      );
      await tester.enterText(textInput('Title'), 'Rent');
      await tester.tap(find.widgetWithText(ZenButton, 'Save category'));
      await tester.pumpAndSettle();

      expect(find.byType(NewCategory), findsNothing);
    });
  });
}
