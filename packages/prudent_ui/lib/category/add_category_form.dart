import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:prudent_proto/generated/prudent/v1/categories.pb.dart';

import '../providers.dart';
import 'new_category.dart';

/// The form that adds a category, wired to the categories list. One place, because the Categories
/// page's add button and its empty state open the same form.
Widget addCategoryForm(WidgetRef ref) => NewCategory(
  onSave:
      ({
        required title,
        required iconKey,
        required description,
        required colorArgb,
        required kind,
      }) => ref
          .read(categoriesProvider.notifier)
          .addCategory(
            CreateCategoryRequest(
              title: title,
              iconKey: iconKey,
              description: description,
              colorArgb: colorArgb,
              kind: kind,
            ),
          ),
);
