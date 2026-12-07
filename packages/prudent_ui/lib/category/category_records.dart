import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:zen_ui_widgets/zen_ui_widgets.dart';

import '../record/record_item.dart';
import 'package:prudent_proto/generated/prudent/v1/categories.pb.dart';
import '../l10n/generated/prudent_localizations.dart';
import '../load_error_view.dart';
import '../providers.dart';

/// Every record in one category — made reachable in Phase 4
/// (docs/prudent-migration-plan.md); it had a `routeName` `main.dart` never wired up.
class CategoryRecords extends ConsumerWidget {
  final Category category;

  const CategoryRecords({super.key, required this.category});
  static const routeName = '/category-records';

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = PrudentLocalizations.of(context);
    final recordsAsync = ref.watch(categoryRecordsProvider(category.id));

    return ZenPageScaffold(
      title: category.title,
      body: recordsAsync.when(
        loading: () => const Center(child: ZenProgressIndicator()),
        error: (error, stack) => LoadErrorView(
          message: t.recordsLoadError,
          error: error,
          stackTrace: stack,
          onRetry: () => ref.invalidate(categoryRecordsProvider(category.id)),
        ),
        data: (records) {
          if (records.isEmpty) {
            return Center(child: Text(t.categoryRecordsEmpty));
          }
          return ListView(
            children: [
              for (final record in records)
                RecordItem(record, category: category),
            ],
          );
        },
      ),
    );
  }
}
