import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../l10n/generated/prudent_localizations.dart';
import '../providers.dart';
import 'local_notification_gateway.dart';
import 'local_notification_gateway_factory.dart';
import 'notification_permission_memory.dart';
import 'plan_reminder_notifications.dart';
import 'reminder_notification_outcome.dart';
import 'reminder_notification_scheduler.dart';
import 'shared_preferences_permission_memory.dart';

/// The device's notification facility. Overridden in tests with a fake, so no test reaches a
/// plugin.
final localNotificationGatewayProvider = Provider<LocalNotificationGateway>(
  (ref) => createLocalNotificationGateway(),
);

/// Whether the user has already been asked for notification permission, kept across launches so a
/// refusal is not prompted again (ADR-058). Overridden in tests, which would otherwise reach the
/// platform's preferences.
final notificationPermissionMemoryProvider = Provider<NotificationPermissionMemory>(
  (ref) => const SharedPreferencesPermissionMemory(),
);

final reminderNotificationSchedulerProvider = Provider<ReminderNotificationScheduler>(
  (ref) => ReminderNotificationScheduler(
    ref.watch(localNotificationGatewayProvider),
    memory: ref.watch(notificationPermissionMemoryProvider),
  ),
);

/// The moment "now" is for working out which reminders are still ahead. Overridden in tests.
final reminderNotificationClockProvider = Provider<DateTime Function()>((ref) => DateTime.now);

/// One reconciliation pass: reads the plans and the occurrences coming up, works out which
/// notifications are still ahead, and makes the device's pending notifications exactly those —
/// scheduling what is missing or changed, cancelling what is stale (M5, jlogicsoftware/prudent#69
/// and #70, ADR-056, ADR-057).
///
/// It is listened to by the signed-in shell, so it runs each time the signed-in shell is built —
/// a sign-in, a launch with a saved session, and the first launch after an app update, which is
/// when what an older version scheduled is replaced — and is dropped on sign-out, when the
/// server-connected app also cancels what was scheduled (`PersonScope`, ADR-197). It runs again
/// whenever [reminderScheduleRevisionProvider] changes: an occurrence skipped, restored or
/// confirmed, a plan edited or deleted, a confirming record removed. Every pass computes the whole
/// wanted set from what the server says now and reconciles to it, so a pass never needs to know what
/// changed and repeating one changes nothing. A failure to read or to schedule is the provider's
/// error state, not swallowed: the in-app reminder centre does not depend on it.
///
/// A plan two devices disagree about has no occurrence in what the repository answers (ADR-163), so
/// it gets no notification until the person settles it; the reminder centre says so, and the pass
/// that follows the store's change schedules it then.
final reminderNotificationSyncProvider = FutureProvider.autoDispose<ReminderNotificationResult>((ref) async {
  ref.watch(reminderScheduleRevisionProvider);
  // A pass superseded while it reads has data older than the one that replaced it, and must not
  // touch the device after it.
  var superseded = false;
  ref.onDispose(() => superseded = true);

  final gateway = ref.watch(localNotificationGatewayProvider);
  // A platform that cannot deliver one is not asked anything, not even for the plans.
  if (!gateway.isSupported) {
    return const ReminderNotificationResult(ReminderNotificationOutcome.unsupported);
  }

  final repository = ref.watch(prudentRepositoryProvider);
  final plans = await repository.listPlans();
  final upcoming = await repository.listUpcomingOccurrences(days: reminderNotificationHorizonDays);

  if (superseded) return const ReminderNotificationResult(ReminderNotificationOutcome.superseded);

  final locale = ref.read(localeProvider);
  final notifications = planReminderNotifications(
    plans: plans.fold((response) => response.plans, (error) => throw error),
    occurrences: upcoming.fold((answer) => answer.value.occurrences, (error) => throw error),
    now: ref.read(reminderNotificationClockProvider)(),
    t: lookupPrudentLocalizations(locale),
    locale: locale.toLanguageTag(),
  );
  return ref.read(reminderNotificationSchedulerProvider).reconcile(notifications);
}, dependencies: [prudentRepositoryProvider]);
