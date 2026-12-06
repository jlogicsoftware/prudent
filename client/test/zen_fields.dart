import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zen_core/zen_core.dart';
import 'package:zen_ui_widgets/zen_ui_widgets.dart';

/// The text input labelled [label], whichever idiom the host platform draws.
///
/// `ZenTextField` is a `TextField` on Material and a Cupertino field on iOS and macOS, chosen by a
/// compile-time constant, so a suite that looks for `TextField` passes on a Linux runner and fails
/// on a Mac. `ZenAmountField` builds on `ZenTextField`, so this finds an amount field too.
Finder textInput(String label) =>
    find.byWidgetPredicate((widget) => widget is ZenTextField && widget.label == label);

/// The text currently in the input [field] (see [textInput]), read from its editable text so it
/// does not depend on which idiom drew it.
String textOf(WidgetTester tester, Finder field) => tester
    .widget<EditableText>(find.descendant(of: field, matching: find.byType(EditableText)))
    .controller
    .text;

/// The icon button named [label]. `ZenIconButton` shows [label] as a tooltip on Material and only
/// as its accessible name on Cupertino, so `find.byTooltip` finds it on one idiom and not the other.
Finder iconButton(String label) =>
    find.byWidgetPredicate((widget) => widget is ZenIconButton && widget.label == label);

/// Picks a date in the picker [ZenDateField] opens on this platform, and returns it as the form
/// is expected to hand it on (`yyyy-MM-dd`).
///
/// iOS opens a Cupertino wheel that starts on today; its day column is turned back one row to
/// yesterday and committed with Done, so what is asserted is the wheel's own selection and not
/// the value it opened on. On the first of a month the row above is the month's last day, which
/// is after the form's last date, so the wheel is left on today there. Every other platform opens
/// Material's calendar, where the first of the current month is picked. Both are always
/// selectable: the form's last date is today. `zenIsIOS` is the constant `ZenDateField` itself
/// chooses by, so this follows the control rather than guessing at it.
Future<String> pickDate(WidgetTester tester, Finder field) async {
  await tester.tap(field);
  await tester.pumpAndSettle();
  final now = DateTime.now();
  final DateTime picked;
  if (zenIsIOS) {
    final wheel = find.byType(CupertinoDatePicker);
    expect(wheel, findsOneWidget);
    if (now.day > 1) {
      // One row of the wheel is 32 logical pixels (cupertino_ui's `_kItemExtent`); dragging the
      // day down by a row brings the day before it to the centre.
      await tester.drag(
        find.descendant(of: wheel, matching: find.text('${now.day}')),
        const Offset(0, 32),
      );
      await tester.pumpAndSettle();
      picked = DateTime(now.year, now.month, now.day - 1);
    } else {
      picked = DateTime(now.year, now.month, now.day);
    }
    await tester.tap(find.text('Done'));
  } else {
    expect(find.byType(CalendarDatePicker), findsOneWidget);
    await tester.tap(find.text('1'));
    await tester.tap(find.text('OK'));
    picked = DateTime(now.year, now.month, 1);
  }
  await tester.pumpAndSettle();
  final month = picked.month.toString().padLeft(2, '0');
  final day = picked.day.toString().padLeft(2, '0');
  return '${picked.year}-$month-$day';
}
