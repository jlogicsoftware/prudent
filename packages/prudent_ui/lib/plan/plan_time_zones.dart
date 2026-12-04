import 'dart:developer' as developer;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_timezone/flutter_timezone.dart';

/// The IANA zones the plan form offers besides the device's own and the plan's current one: a short
/// list of widely used ids, none of which either the server or Prudent Local refuses. A plan's zone
/// is explicit and never inferred (`plans.proto`, `Recurrence.time_zone`), and a fixed offset is
/// refused because it does not follow daylight saving, so this is a list of regions.
const planTimeZoneChoices = [
  'UTC',
  'Europe/London',
  'Europe/Lisbon',
  'Europe/Paris',
  'Europe/Berlin',
  'Europe/Warsaw',
  'Europe/Prague',
  'Europe/Rome',
  'Europe/Madrid',
  'Europe/Kyiv',
  'Europe/Vilnius',
  'Europe/Istanbul',
  'America/New_York',
  'America/Chicago',
  'America/Denver',
  'America/Los_Angeles',
  'America/Toronto',
  'America/Sao_Paulo',
  'Asia/Dubai',
  'Asia/Kolkata',
  'Asia/Singapore',
  'Asia/Tokyo',
  'Australia/Sydney',
  'Pacific/Auckland',
];

/// The zones to offer: the choices above, with [extra] — the device's zone and a plan's current one —
/// first when it is not among them, so a select never holds a value it does not list.
List<String> planTimeZoneOptions(Iterable<String?> extra) {
  final options = <String>[];
  for (final zone in extra) {
    if (zone != null && zone.isNotEmpty && !options.contains(zone)) options.add(zone);
  }
  for (final zone in planTimeZoneChoices) {
    if (!options.contains(zone)) options.add(zone);
  }
  return options;
}

/// Reads the device's own IANA zone id, or null when the platform cannot say. A new plan starts in
/// it; when it is null the form asks for a choice rather than guessing one. A failure is logged, not
/// swallowed: the person is asked instead, which is the answer that cannot be wrong.
final deviceTimeZoneProvider = FutureProvider<String?>((ref) async {
  try {
    final zone = await FlutterTimezone.getLocalTimezone();
    return zone.identifier;
  } catch (error, stack) {
    developer.log(
      'The device time zone could not be read',
      name: 'prudent',
      level: 900,
      error: error,
      stackTrace: stack,
    );
    return null;
  }
});
