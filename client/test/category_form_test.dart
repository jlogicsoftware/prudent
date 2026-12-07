// The category form (jlogicsoftware/prudent#103) on the framework's buttons, and its two domain
// grids — colour and icon — which stay Prudent's own but must be reachable by keyboard and show
// where focus is. What is asserted is what reaches onSave, and that a key press alone can pick.
import 'dart:ui' show Tristate;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prudent_ui/category/category_color_swatch.dart';
import 'package:prudent_ui/category/category_icon_choice.dart';
import 'package:prudent_ui/category/category_icons.dart';
import 'package:prudent_ui/category/new_category.dart';
import 'package:prudent_ui/l10n/generated/prudent_localizations.dart';
import 'package:zen_core/zen_core.dart' show zenIsApplePlatform, zenIsMobile;
import 'package:zen_ui_widgets/zen_ui_widgets.dart';
import 'zen_fields.dart';

class _Saved {
  _Saved(this.title, this.iconKey, this.description, this.colorArgb);
  final String title;
  final String iconKey;
  final String description;
  final int colorArgb;
}

void main() {
  _Saved? saved;

  Future<void> open(WidgetTester tester) async {
    saved = null;
    tester.view.physicalSize = const Size(800, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: [...PrudentLocalizations.localizationsDelegates, ...GlobalMaterialLocalizations.delegates, zenWidgetsLocaleDelegate],
        supportedLocales: PrudentLocalizations.supportedLocales,
        home: Scaffold(
          body: NewCategory(
            onSave:
                ({required title, required iconKey, required description, required colorArgb, required kind}) =>
                    saved = _Saved(title, iconKey, description, colorArgb),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// The ring [FocusRing] draws: a bordered box in the theme's primary colour.
  Finder ringWithin(Finder control) => find.descendant(
    of: control,
    matching: find.byWidgetPredicate((widget) {
      if (widget is! DecoratedBox) return false;
      final decoration = widget.decoration;
      return decoration is BoxDecoration &&
          decoration.shape == BoxShape.rectangle &&
          decoration.border is Border &&
          (decoration.border! as Border).top.width == zenFocusRingWidth;
    }),
  );

  /// Tabs until [target] holds focus, failing rather than looping if it never does.
  Future<void> tabTo(WidgetTester tester, Finder target) async {
    for (var i = 0; i < 80; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      final element = tester.element(target);
      if (_holdsFocus(element)) return;
    }
    fail('focus never reached $target');
  }

  group('buttons', () {
    testWidgets('are the framework\'s', (tester) async {
      await open(tester);
      expect(find.widgetWithText(ZenButton, 'Cancel'), findsOneWidget);
      expect(find.widgetWithText(ZenButton, 'Save category'), findsOneWidget);
    });

    testWidgets('Save hands back what was typed, the default colour and the first icon', (tester) async {
      await open(tester);
      await tester.enterText(textInput('Title'), '  Groceries ');
      await tester.tap(find.widgetWithText(ZenButton, 'Save category'));
      await tester.pumpAndSettle();

      expect(saved, isNotNull);
      expect(saved!.title, 'Groceries');
      expect(saved!.iconKey, prudentCategoryIcons.keys.first);
      expect(saved!.colorArgb, Colors.blue.toARGB32());
    });

    testWidgets('an empty title is refused with a dialog whose OK is a framework button', (tester) async {
      await open(tester);
      await tester.tap(find.widgetWithText(ZenButton, 'Save category'));
      await tester.pumpAndSettle();

      expect(saved, isNull);
      expect(find.byType(AlertDialog), findsOneWidget);
      final ok = find.descendant(of: find.byType(AlertDialog), matching: find.byType(ZenButton));
      expect(ok, findsOneWidget);

      await tester.tap(ok);
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
    });
  });

  group('colour and icon grids', () {
    // Touch sizes are a phone's rule, so they are checked when the suite is compiled for one
    // (`ZEN_PLATFORM=ios` or `android`); the segmented control meets it since jZenDev/jZen#352.
    testWidgets('every control is large enough to touch and has a name', (tester) async {
      final handle = tester.ensureSemantics();
      await open(tester);
      if (zenIsMobile) {
        await expectLater(
          tester,
          meetsGuideline(zenIsApplePlatform ? iOSTapTargetGuideline : androidTapTargetGuideline),
        );
      }
      await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
      handle.dispose();
    });

    testWidgets('each colour and icon is named, and only the picked one is selected', (tester) async {
      final handle = tester.ensureSemantics();
      await open(tester);

      // The default is one of the offered colours, so one swatch starts selected and shows a tick.
      final blue = tester.getSemantics(find.byType(CategoryColorSwatch).first);
      expect(blue.label, 'Blue');
      expect(blue.flagsCollection.isSelected, Tristate.isTrue);
      expect(
        find.descendant(of: find.byType(CategoryColorSwatch), matching: find.byIcon(Icons.check)),
        findsOneWidget,
      );
      expect(blue.flagsCollection.isButton, isTrue);
      expect(tester.getSemantics(find.byType(CategoryColorSwatch).at(1)).label, 'Red');

      final firstIcon = tester.getSemantics(find.byType(CategoryIconChoice).first);
      expect(firstIcon.label, isNot(isEmpty));
      expect(firstIcon.flagsCollection.isSelected, Tristate.isTrue);
      expect(
        tester.getSemantics(find.byType(CategoryIconChoice).at(1)).flagsCollection.isSelected,
        Tristate.isFalse,
      );

      await tester.tap(find.byType(CategoryColorSwatch).at(1));
      await tester.pump();
      expect(tester.getSemantics(find.byType(CategoryColorSwatch).at(1)).flagsCollection.isSelected, Tristate.isTrue);
      expect(tester.getSemantics(find.byType(CategoryColorSwatch).first).flagsCollection.isSelected, Tristate.isFalse);
      handle.dispose();
    });

    // A screen reader does not touch the screen: it invokes the node's tap action, which a
    // `Semantics` that excludes its descendants silently drops.
    testWidgets('a screen reader can pick a colour and an icon', (tester) async {
      final handle = tester.ensureSemantics();
      await open(tester);
      await tester.enterText(textInput('Title'), 'Rent');

      tester.semantics.tap(find.semantics.byLabel('Red'));
      await tester.pump();
      final iconLabel = tester.getSemantics(find.byType(CategoryIconChoice).at(1)).label;
      tester.semantics.tap(find.semantics.byLabel(iconLabel));
      await tester.pump();
      await tester.tap(find.widgetWithText(ZenButton, 'Save category'));
      await tester.pumpAndSettle();

      expect(saved!.colorArgb, prudentCategoryColors[1].toARGB32());
      expect(saved!.iconKey, prudentCategoryIcons.keys.elementAt(1));
      handle.dispose();
    });

    testWidgets('a tap still picks a colour and an icon', (tester) async {
      await open(tester);
      await tester.enterText(textInput('Title'), 'Rent');
      await tester.tap(find.byType(CategoryColorSwatch).at(2));
      await tester.tap(find.byType(CategoryIconChoice).at(1));
      await tester.tap(find.widgetWithText(ZenButton, 'Save category'));
      await tester.pumpAndSettle();

      expect(saved!.colorArgb, prudentCategoryColors[2].toARGB32());
      expect(saved!.iconKey, prudentCategoryIcons.keys.elementAt(1));
    });

    testWidgets('a colour can be reached and picked with the keyboard alone, and shows a focus ring', (
      tester,
    ) async {
      await open(tester);
      await tester.enterText(textInput('Title'), 'Rent');
      final swatch = find.byType(CategoryColorSwatch).at(3);
      expect(ringWithin(swatch), findsNothing);

      await tabTo(tester, swatch);
      expect(ringWithin(swatch), findsOneWidget);

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      await tester.tap(find.widgetWithText(ZenButton, 'Save category'));
      await tester.pumpAndSettle();

      expect(saved!.colorArgb, prudentCategoryColors[3].toARGB32());
    });

    testWidgets('an icon can be reached and picked with the keyboard alone, and shows a focus ring', (
      tester,
    ) async {
      await open(tester);
      await tester.enterText(textInput('Title'), 'Rent');
      final choice = find.byType(CategoryIconChoice).at(2);
      expect(ringWithin(choice), findsNothing);

      await tabTo(tester, choice);
      expect(ringWithin(choice), findsOneWidget);

      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pump();
      await tester.tap(find.widgetWithText(ZenButton, 'Save category'));
      await tester.pumpAndSettle();

      expect(saved!.iconKey, prudentCategoryIcons.keys.elementAt(2));
    });
  });
}

/// Whether focus sits on, or anywhere below, the widget [element] belongs to.
bool _holdsFocus(Element element) {
  final focused = FocusManager.instance.primaryFocus?.context;
  if (focused == null) return false;
  var found = false;
  void visit(Element e) {
    if (found) return;
    if (identical(e, focused)) {
      found = true;
      return;
    }
    e.visitChildren(visit);
  }

  visit(element);
  return found;
}
