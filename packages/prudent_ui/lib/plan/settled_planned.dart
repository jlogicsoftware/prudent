import 'package:meta/meta.dart' show immutable;

/// A list read from plans — occurrences or reminders — together with which plans it leaves out
/// because two of the person's devices disagree about them (Prudent Local, ADR-113, ADR-163).
///
/// A plan two devices edited differently has no occurrence in any list and no reminder until the
/// person settles it, and a bare list reads as "nothing is planned" when it means "nothing is
/// planned that the devices agree on". As with `SettledAccounts` and `SettledFigures`, the caveat
/// travels in the same answer as the list, so a screen cannot show one without the other. The server
/// holds one copy of the ledger, so its answers leave out nothing.
@immutable
final class SettledPlanned<T> {
  /// The list, its entries read from settled plans and occurrences only.
  final T value;

  /// The ids of the plans the list leaves something out of, distinct and sorted: all of a plan's
  /// entries when the devices disagree about the plan, or only the one they disagree about when it is
  /// a single occurrence (a skip against a payment). It names plans, not occurrences, because that is
  /// what the ledger keys its answer by and what a person settles; it does not say which of the two.
  final List<String> leftOutPlans;

  const SettledPlanned(this.value, [this.leftOutPlans = const []]);

  /// How many plans the list leaves out; zero when it is settled.
  int get leftOut => leftOutPlans.length;

  /// Whether the list leaves out [planId]'s entries.
  bool leavesOut(String planId) => leftOutPlans.contains(planId);

  /// The same caveat over another value, for a list that was filtered or has one entry replaced.
  SettledPlanned<R> withValue<R>(R value) => SettledPlanned(value, leftOutPlans);

  /// Two answers of one screen read as one: [value] is made from both values, and a plan either
  /// leaves out is left out once.
  static SettledPlanned<R> join<A, B, R>(
    SettledPlanned<A> first,
    SettledPlanned<B> second,
    R Function(A first, B second) combine,
  ) => SettledPlanned(
    combine(first.value, second.value),
    {...first.leftOutPlans, ...second.leftOutPlans}.toList()..sort(),
  );
}
