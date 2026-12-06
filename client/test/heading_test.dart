// A title that is a heading is announced as one, so a screen reader can jump between them.
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:prudent_ui/heading.dart';

void main() {
  testWidgets('Heading is announced as a heading and keeps its text and style', (tester) async {
    final handle = tester.ensureSemantics();
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Heading('Planned cash flow', style: TextStyle(fontSize: 30), textAlign: TextAlign.center),
        ),
      ),
    );

    final node = tester.getSemantics(find.text('Planned cash flow'));
    expect(node.flagsCollection.isHeader, isTrue);
    final text = tester.widget<Text>(find.text('Planned cash flow'));
    expect(text.style?.fontSize, 30);
    expect(text.textAlign, TextAlign.center);
    handle.dispose();
  });
}
