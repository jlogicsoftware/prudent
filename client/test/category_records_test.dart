// A category's records are all of them, whatever the records tab is filtered to
// (jlogicsoftware/prudent#79), and each row can be told apart: its category is named for a screen
// reader and its icon is visible on any colour.
import 'package:fixnum/fixnum.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:prudent_proto/generated/prudent/v1/categories.pb.dart';
import 'package:prudent_proto/generated/prudent/v1/records.pb.dart';
import 'package:prudent_ui/category/category_icons.dart';
import 'package:prudent_ui/category/category_records.dart';
import 'package:prudent_ui/l10n/generated/prudent_localizations.dart';
import 'package:prudent_ui/providers.dart';
import 'package:prudent_ui/prudent_repository.dart';
import 'package:prudent_ui/record/record_filter.dart';
import 'package:prudent_ui/record/record_item.dart';
import 'package:zen_core/zen_core.dart';
import 'package:zen_ui_widgets/zen_ui_widgets.dart';

final _food = Category(id: 'food', title: 'Food', colorArgb: Colors.yellow.toARGB32());

Record _record(String id, String title) => Record(
  id: id,
  title: title,
  categoryId: 'food',
  amountMinor: Int64(-100),
  currency: 'EUR',
  date: '2026-12-01',
);

/// Answers a filtered list as the real repositories do: by title, or by category.
class _Repository implements PrudentRepository {
  final records = [_record('1', 'Lunch'), _record('2', 'Dinner')];

  @override
  Future<ZenResult<ListRecordsResponse>> listRecords({RecordFilter? filter}) async {
    return ZenResult.ok(
      ListRecordsResponse(
        records: [
          for (final r in records)
            if ((filter?.categoryId == null || r.categoryId == filter!.categoryId) &&
                (filter?.search == null || r.title.contains(filter!.search!)))
              r,
        ],
      ),
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError('${invocation.memberName}');
}

Future<ProviderContainer> _pump(WidgetTester tester, _Repository repository) async {
  final container = ProviderContainer(
    overrides: [prudentRepositoryProvider.overrideWithValue(repository)],
  );
  addTearDown(container.dispose);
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
        home: CategoryRecords(category: _food),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return container;
}

/// WCAG's contrast between two opaque colours.
double _contrast(Color a, Color b) {
  final first = a.computeLuminance() + 0.05;
  final second = b.computeLuminance() + 0.05;
  return first > second ? first / second : second / first;
}

void main() {
  testWidgets('the records tab filter does not hide records of the category', (tester) async {
    final container = await _pump(tester, _Repository());
    container.read(recordFilterProvider.notifier).apply(const RecordFilter(search: 'Lunch'));
    await tester.pumpAndSettle();

    expect(find.byType(RecordItem), findsNWidgets(2));
  });

  testWidgets('it is read again when records change', (tester) async {
    final repository = _Repository();
    final container = await _pump(tester, repository);

    repository.records.add(_record('3', 'Supper'));
    container.invalidate(recordsProvider);
    await tester.pumpAndSettle();

    expect(find.text('Supper'), findsOneWidget);
  });

  testWidgets('a row names its category and meets the labelled and contrast rules', (tester) async {
    final handle = tester.ensureSemantics();
    await _pump(tester, _Repository());

    expect(find.bySemanticsLabel(RegExp('Food')), findsWidgets);
    await expectLater(tester, meetsGuideline(textContrastGuideline));
    await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
    handle.dispose();
  });

  test('the icon on a category colour has a contrast of at least 4.5:1', () {
    for (final color in [...prudentCategoryColors, Colors.black, Colors.grey]) {
      expect(_contrast(color, onCategoryColor(color)), greaterThanOrEqualTo(4.5), reason: '$color');
    }
  });
}
