import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:zen_ui_widgets/zen_ui_widgets.dart';

import 'package:prudent_proto/generated/prudent/v1/categories.pb.dart';
import '../form_error_text.dart';
import '../form_save_error.dart';
import '../l10n/generated/prudent_localizations.dart';
import 'category_choice_names.dart';
import 'category_color_swatch.dart';
import 'category_icon_choice.dart';
import 'category_icons.dart';
import '../pop_own_route.dart';

/// Shared create/edit form. The caller decides whether the result becomes a
/// [CreateCategoryRequest] or an [UpdateCategoryRequest] — both carry the same four fields, so
/// this widget stays agnostic between them and just hands back the values.
class NewCategory extends StatefulWidget {
  const NewCategory({super.key, required this.onSave, this.initialCategory});

  final Category? initialCategory;
  final FutureOr<void> Function({
    required String title,
    required String iconKey,
    required String description,
    required int colorArgb,
    required CategoryKind kind,
  })
  onSave;

  @override
  State<NewCategory> createState() => _NewCategoryState();
}

class _NewCategoryState extends State<NewCategory> {
  final _titleController = TextEditingController();
  final _descriptionController = TextEditingController();
  late String _selectedIconKey;
  late int _selectedColorArgb;
  late bool _isExpense;
  bool _saving = false;
  String? _failure;

  @override
  void initState() {
    super.initState();
    final initial = widget.initialCategory;
    if (initial != null) {
      _titleController.text = initial.title;
      _descriptionController.text = initial.description;
      _selectedIconKey = initial.iconKey;
      _selectedColorArgb = initial.colorArgb;
      // A category that predates the kind shows as an expense until the user chooses.
      _isExpense = initial.kind != CategoryKind.CATEGORY_KIND_INCOME;
    } else {
      _isExpense = true;
      _selectedIconKey = prudentCategoryIcons.keys.first;
      // One of the offered colours, so a swatch shows what will be saved.
      _selectedColorArgb = prudentCategoryColors.first.toARGB32();
    }
  }

  Future<void> _submit() async {
    if (_titleController.text.trim().isEmpty) {
      final t = PrudentLocalizations.of(context);
      showDialog(
        context: context,
        builder:
            (ctx) => AlertDialog(
              title: Text(t.invalidInputTitle),
              content: Text(t.categoryInvalidInput),
              actions: [
                ZenButton(label: t.okay, variant: ZenButtonVariant.text, onPressed: () => Navigator.pop(ctx)),
              ],
            ),
      );
      return;
    }

    final t = PrudentLocalizations.of(context);
    setState(() {
      _saving = true;
      _failure = null;
    });
    try {
      await widget.onSave(
        title: _titleController.text.trim(),
        iconKey: _selectedIconKey,
        description: _descriptionController.text.trim(),
        colorArgb: _selectedColorArgb,
        kind: _isExpense ? CategoryKind.CATEGORY_KIND_EXPENSE : CategoryKind.CATEGORY_KIND_INCOME,
      );
    } catch (error) {
      // The sheet stays open with what was typed, and says the category was not saved. The
      // sentence is built first because that logs the failure, also when the sheet is already gone.
      final failure = categorySaveErrorText(t, error);
      if (!mounted) return;
      setState(() {
        _saving = false;
        _failure = failure;
      });
      return;
    }
    if (mounted) popOwnRoute(context);
  }

  @override
  void dispose() {
    _titleController.dispose();
    _descriptionController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = PrudentLocalizations.of(context);
    final selectedColor = Color(_selectedColorArgb);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 48, 16, 16),
      child: SingleChildScrollView(
        child: Column(
          children: [
            ZenTextField(
              label: t.categoryTitleField,
              controller: _titleController,
              maxLength: 50,
            ),
            const SizedBox(height: 16),
            ZenSegmentedControl<bool>(
              segments: [
                ZenSegment(value: true, label: t.recordsExpense),
                ZenSegment(value: false, label: t.recordsIncome),
              ],
              selected: _isExpense,
              onChanged: (value) => setState(() => _isExpense = value),
            ),
            const SizedBox(height: 16),
            ZenTextField(
              label: t.categoryDescriptionField,
              controller: _descriptionController,
              maxLength: 500,
              minLines: 3,
              maxLines: 5,
            ),
            const SizedBox(height: 16),
            GridView(
              shrinkWrap: true,
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 5,
                mainAxisExtent: 50,
                crossAxisSpacing: 8,
                mainAxisSpacing: 8,
              ),
              children: [
                for (final c in prudentCategoryColors)
                  CategoryColorSwatch(
                    color: c,
                    label: categoryColorName(t, c),
                    selected: c.toARGB32() == _selectedColorArgb,
                    onTap: () => setState(() => _selectedColorArgb = c.toARGB32()),
                  ),
              ],
            ),
            Container(
              height: 200,
              margin: const EdgeInsets.only(top: 16, bottom: 16),
              child: GridView(
                shrinkWrap: true,
                // The viewport clips what overflows it, and a FocusRing sits 4px outside its
                // control; without room the first and last rows' rings would be cut off.
                padding: const EdgeInsets.all(4),
                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: 5,
                  mainAxisExtent: 50,
                  crossAxisSpacing: 8,
                  mainAxisSpacing: 8,
                ),
                children: [
                  for (final entry in prudentCategoryIcons.entries)
                    CategoryIconChoice(
                      icon: entry.value,
                      label: categoryIconName(t, entry.key),
                      color: selectedColor,
                      selected: _selectedIconKey == entry.key,
                      onTap: () => setState(() => _selectedIconKey = entry.key),
                    ),
                ],
              ),
            ),
            if (_failure != null) FormErrorText(_failure!),
            Row(
              children: [
                ZenButton(
                  label: t.cancel,
                  variant: ZenButtonVariant.text,
                  onPressed: () => Navigator.pop(context),
                ),
                const Spacer(),
                ZenButton(label: t.categorySave, isLoading: _saving, onPressed: _submit),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
