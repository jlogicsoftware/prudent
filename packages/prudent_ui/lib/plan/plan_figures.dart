import 'package:intl/intl.dart';

import 'package:prudent_proto/generated/prudent/v1/plans.pb.dart';
import '../l10n/generated/prudent_localizations.dart';
import '../money.dart';

/// The reminder lead times a plan may carry, in days before an occurrence (ADR-054). Anything else
/// is refused by the server and by Prudent Local, never rounded, so the form offers only these.
const planLeadDayChoices = [0, 1, 2, 3, 7];

/// The lead time the contract names for a reminder that has none set (`plans.proto`,
/// `Reminder.lead_days`): one day.
const planDefaultLeadDays = 1;

/// The largest interval and occurrence count a recurrence takes (`RecurrenceRule`).
const planMaxInterval = 1000;
const planMaxOccurrenceCount = 10000;

/// A reminder's lead time in days, or the contract's default when it names none.
int planLeadDays(Reminder reminder) =>
    reminder.hasLeadDays() ? reminder.leadDays : planDefaultLeadDays;

/// Whether [frequency] repeats, which is when an interval and an end condition apply. ONCE takes
/// neither.
bool planRepeats(RecurrenceFrequency frequency) =>
    frequency != RecurrenceFrequency.RECURRENCE_FREQUENCY_ONCE &&
    frequency != RecurrenceFrequency.RECURRENCE_FREQUENCY_UNSPECIFIED;

/// The frequencies a person can choose, in the order they are offered.
const planFrequencyChoices = [
  RecurrenceFrequency.RECURRENCE_FREQUENCY_ONCE,
  RecurrenceFrequency.RECURRENCE_FREQUENCY_DAILY,
  RecurrenceFrequency.RECURRENCE_FREQUENCY_WEEKLY,
  RecurrenceFrequency.RECURRENCE_FREQUENCY_MONTHLY,
  RecurrenceFrequency.RECURRENCE_FREQUENCY_YEARLY,
];

String planFrequencyLabel(PrudentLocalizations t, RecurrenceFrequency frequency) =>
    switch (frequency) {
      RecurrenceFrequency.RECURRENCE_FREQUENCY_DAILY => t.planFrequencyDaily,
      RecurrenceFrequency.RECURRENCE_FREQUENCY_WEEKLY => t.planFrequencyWeekly,
      RecurrenceFrequency.RECURRENCE_FREQUENCY_MONTHLY => t.planFrequencyMonthly,
      RecurrenceFrequency.RECURRENCE_FREQUENCY_YEARLY => t.planFrequencyYearly,
      _ => t.planFrequencyOnce,
    };

/// The plural noun an interval counts, for a label like "Repeat every (number of days)".
String planFrequencyUnit(PrudentLocalizations t, RecurrenceFrequency frequency) =>
    switch (frequency) {
      RecurrenceFrequency.RECURRENCE_FREQUENCY_WEEKLY => t.planUnitWeeks,
      RecurrenceFrequency.RECURRENCE_FREQUENCY_MONTHLY => t.planUnitMonths,
      RecurrenceFrequency.RECURRENCE_FREQUENCY_YEARLY => t.planUnitYears,
      _ => t.planUnitDays,
    };

/// A `YYYY-MM-DD` date as a readable one; the raw text if it is somehow not a date, so a date is
/// never shown blank or guessed.
String planDateText(String wire, String locale) {
  final date = DateTime.tryParse(wire);
  return date == null ? wire : DateFormat.yMMMd(locale).format(date);
}

/// How often a plan repeats, in words: "Monthly", "Every 3 months".
String planPatternText(PrudentLocalizations t, Recurrence recurrence) {
  final interval = recurrence.interval;
  if (interval <= 1) return planFrequencyLabel(t, recurrence.frequency);
  return switch (recurrence.frequency) {
    RecurrenceFrequency.RECURRENCE_FREQUENCY_WEEKLY => t.planEveryWeeks(interval),
    RecurrenceFrequency.RECURRENCE_FREQUENCY_MONTHLY => t.planEveryMonths(interval),
    RecurrenceFrequency.RECURRENCE_FREQUENCY_YEARLY => t.planEveryYears(interval),
    _ => t.planEveryDays(interval),
  };
}

/// A plan's schedule as one sentence: when it starts, how often, and how it ends.
String planRecurrenceText(PrudentLocalizations t, Recurrence recurrence, String locale) {
  final start = planDateText(recurrence.startDate, locale);
  if (!planRepeats(recurrence.frequency)) return t.planRecurrenceOnce(start);
  final pattern = planPatternText(t, recurrence);
  return switch (recurrence.whichEnd()) {
    Recurrence_End.untilDate => t.planRecurrenceUntil(
      pattern,
      start,
      planDateText(recurrence.untilDate, locale),
    ),
    Recurrence_End.occurrenceCount => t.planRecurrenceCount(
      pattern,
      start,
      recurrence.occurrenceCount,
    ),
    Recurrence_End.notSet => t.planRecurrenceForever(pattern, start),
  };
}

/// A plan's reminder in words: off, or on with its lead time.
String planReminderText(PrudentLocalizations t, Reminder reminder) =>
    reminder.enabled
        ? t.planReminderOn(t.planLeadTime(planLeadDays(reminder)))
        : t.planReminderOff;

/// A plan's signed amount with its currency, as the lists draw it: `-1200.00 PLN`.
String planAmountText(Plan plan) => '${formatMinorUnits(plan.amountMinor)} ${plan.currency}';
