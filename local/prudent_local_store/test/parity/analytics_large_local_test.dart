// The large synthetic ledger of unit 7 (ADR-118) through the local backend alone: every step is
// accepted, every analytics question answers a figure that reaches its window's edge, and how long
// Local takes is printed. The comparison with the server's figures is tools/prudent_parity_server's
// `analytics_large_test.dart`. The same run adds one cent to a figure of its own answers and shows
// that the engine's comparison would see it (the check `analytics.json` has had since unit 7,
// jlogicsoftware/prudent#276).
@Timeout(Duration(minutes: 10))
library;

import 'package:prudent_local_core/parity.dart';
import 'package:prudent_local_store/parity.dart';
import 'package:test/test.dart';

void main() {
  test('the large ledger runs through the local backend', () async {
    final today = DateTime.now().toUtc();
    final scenario = AnalyticsScenarios.large(today: today);
    var questions = 0;
    final answers = <String, Map<String, Object?>>{};
    final local = StoreBackend();
    final bindings = ParityBindings();
    await local.open(scenario.name);
    final clock = Stopwatch()..start();
    try {
      for (final (index, step) in scenario.steps.indexed) {
        final result = await local.ops[step.op]!(step.input, bindings);
        expect(
          result.observation['outcome'],
          step.outcome,
          reason: 'step $index ${step.op} ${step.input}: ${result.observation}',
        );
        if (step.bindAs != null) bindings.bind(step.bindAs!, result.createdId!);
        if (step.op.startsWith('analytics.')) {
          questions++;
          // The first answer of each question that holds a figure.
          final figures = result.observation['items'] ?? result.observation['periods'];
          if (figures is Map && figures.isNotEmpty) {
            answers.putIfAbsent(step.op, () => result.observation);
          }
          expect(
            AnalyticsScenarios.shortfall(step.op, step.input, result.observation, today: today),
            isNull,
          );
        }
      }
    } finally {
      await local.close();
    }
    expect(questions, greaterThan(0));
    // One cent more in the first figure of a category answer and of a period answer is a
    // difference, and the answer unchanged is not: the large run's comparison is to the cent.
    for (final (op, key) in [
      ('analytics.spendByCategory', 'items'),
      ('analytics.spendByPeriod', 'periods'),
    ]) {
      final answer = answers[op];
      expect(answer, isNotNull, reason: '$op never answered a figure to compare');
      final figures = answer![key]! as Map<String, Object?>;
      final first = figures.entries.first;
      final off = {
        ...answer,
        key: {...figures, first.key: (int.parse(first.value! as String) + 1).toString()},
      };
      expect(ParityEngine.differences(op, answer, answer), isEmpty);
      expect(ParityEngine.differences(op, answer, off).map((d) => d.path), [
        '$key.${first.key}',
      ], reason: op);
    }
    // ignore: avoid_print
    print('${scenario.steps.length} steps in ${clock.elapsed}');
  });
}
