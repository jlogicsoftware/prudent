// The bar chart is painted, so a screen reader hears nothing unless the painter describes each
// bar. One node per bar, carrying the month in full and the amount.
import 'package:flutter/rendering.dart' show SemanticsNode;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:prudent_ui/analytics/bar_chart_painter.dart';

Future<void> _pump(WidgetTester tester, List<ChartBar> bars) => tester.pumpWidget(
  MaterialApp(
    home: Scaffold(
      body: SizedBox(
        width: 300,
        height: 200,
        child: CustomPaint(
          painter: BarChartPainter(
            bars: bars,
            barColor: Colors.blue,
            labelStyle: const TextStyle(fontSize: 14),
          ),
        ),
      ),
    ),
  ),
);

/// The labelled nodes the chart's painter contributed, in tree order, each with its rectangle in
/// the chart's own coordinates.
List<({String label, Rect rect})> _labelled(WidgetTester tester) {
  final chart = find.descendant(of: find.byType(SizedBox), matching: find.byType(CustomPaint));
  final found = <({String label, Rect rect})>[];
  void visit(SemanticsNode node) {
    if (node.label.isNotEmpty) found.add((label: node.label, rect: node.rect));
    node.visitChildren((child) {
      visit(child);
      return true;
    });
  }

  visit(tester.getSemantics(chart));
  return found;
}

void main() {
  testWidgets('every bar is announced with its own label, left to right', (tester) async {
    final handle = tester.ensureSemantics();
    await _pump(tester, const [
      ChartBar(label: 'Jan', value: 10, semanticLabel: 'January 2026: 10.00 EUR'),
      ChartBar(label: 'Feb', value: 0, semanticLabel: 'February 2026: 0.00 EUR'),
      ChartBar(label: 'Mar', value: 30, semanticLabel: 'March 2026: 30.00 EUR'),
    ]);

    final nodes = _labelled(tester);
    expect(nodes.map((n) => n.label), [
      'January 2026: 10.00 EUR',
      'February 2026: 0.00 EUR',
      'March 2026: 30.00 EUR',
    ]);
    expect(nodes[0].rect.right, lessThanOrEqualTo(nodes[1].rect.left));
    expect(nodes[1].rect.right, lessThanOrEqualTo(nodes[2].rect.left));
    handle.dispose();
  });

  testWidgets('a bar with no description falls back to its label', (tester) async {
    final handle = tester.ensureSemantics();
    await _pump(tester, const [ChartBar(label: 'Jan', value: 10)]);
    expect(_labelled(tester).map((n) => n.label), ['Jan']);
    handle.dispose();
  });

  testWidgets('no bars, no nodes', (tester) async {
    final handle = tester.ensureSemantics();
    await _pump(tester, const []);
    expect(tester.takeException(), isNull);
    expect(_labelled(tester), isEmpty);
    handle.dispose();
  });
}
