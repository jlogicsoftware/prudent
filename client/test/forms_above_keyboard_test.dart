// A form presented on a phone keeps its buttons reachable while the software keyboard is open
// (jZenDev/jZen#354, ADR-174). The sheet is jZen's; what is Prudent's is that each form scrolls and
// still fits the room above the keyboard, which a form with a fixed height would overflow. A sheet
// exists only compiled for a phone (`ZEN_PLATFORM=ios` or `android`); elsewhere it is a dialog.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:prudent_proto/generated/prudent/v1/accounts.pb.dart';
import 'package:prudent_proto/generated/prudent/v1/categories.pb.dart';
import 'package:prudent_ui/account/account_new.dart';
import 'package:prudent_ui/category/new_category.dart';
import 'package:prudent_ui/l10n/generated/prudent_localizations.dart';
import 'package:prudent_ui/providers.dart';
import 'package:prudent_ui/record/new_record.dart';
import 'package:prudent_ui/record/new_transfer.dart';
import 'package:prudent_ui/record/records_filter_sheet.dart';
import 'package:zen_core/zen_core.dart' show zenIsMobile;
import 'package:zen_ui_widgets/zen_ui_widgets.dart';

class _Accounts extends AccountsNotifier {
  @override
  Future<List<Account>> build() async => [
    Account(id: 'bank', name: 'Bank', balances: [CurrencyBalance(currency: 'PLN')]),
    Account(id: 'cash', name: 'Cash', balances: [CurrencyBalance(currency: 'PLN')]),
  ];
}

class _Categories extends CategoriesNotifier {
  @override
  Future<List<Category>> build() async => [Category(id: 'food', title: 'Food')];
}

/// Each form with the label of the button that finishes it.
final Map<String, (Widget Function(), String)> _forms = {
  'record': (
    () => NewRecord(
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
    'Save expense',
  ),
  'transfer': (
    () => NewTransfer(
      onSave:
          ({
            required title,
            required fromAmountInput,
            required fromCurrency,
            required fromAccountId,
            required toAmountInput,
            required toCurrency,
            required toAccountId,
            required date,
          }) {},
    ),
    'Transfer',
  ),
  'filter': (() => const RecordsFilterSheet(), 'Apply'),
  'account': (() => AccountNew(onAddAccount: (_) {}), 'Add account'),
  'category': (
    () => NewCategory(
      onSave:
          ({
            required title,
            required iconKey,
            required description,
            required colorArgb,
            required kind,
          }) {},
    ),
    'Save category',
  ),
};

Future<void> _present(WidgetTester tester, Widget form, Size size) async {
  tester.view.physicalSize = size;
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
        home: Scaffold(
          body: Builder(
            builder:
                (context) => ZenButton(
                  label: 'open',
                  onPressed: () => showAdaptivePresentation<void>(context, builder: (_) => form),
                ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
}

void main() {
  // A phone upright and on its side, each with a keyboard of the height it typically has there. The
  // portrait window is wider than a phone's because the test font draws every glyph as a full
  // square, which overflows rows that fit with a real font; what is asserted here is the height.
  const windows = {
    'portrait': (Size(600, 800), 330.0),
    'landscape': (Size(800, 390), 200.0),
  };

  for (final MapEntry(key: orientation, value: (size, keyboard)) in windows.entries) {
    for (final MapEntry(key: name, value: (form, button)) in _forms.entries) {
      testWidgets(
        'the $name form can be finished above the keyboard, $orientation',
        (tester) async {
          await _present(tester, form(), size);
          tester.view.viewInsets = FakeViewPadding(bottom: keyboard);
          await tester.pumpAndSettle();
          final finish = find.widgetWithText(ZenButton, button);
          await tester.ensureVisible(finish);
          await tester.pumpAndSettle();

          expect(tester.takeException(), isNull);
          expect(tester.getRect(finish).bottom, lessThanOrEqualTo(size.height - keyboard));
        },
        skip: !zenIsMobile,
      );
    }
  }
}
