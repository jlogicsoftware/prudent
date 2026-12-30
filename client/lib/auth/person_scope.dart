import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:prudent_ui/log_failure.dart';
import 'package:prudent_ui/notification/notification_providers.dart';
import 'package:prudent_ui/providers.dart';
import 'package:zen_core/zen_core.dart';
import 'package:zen_identity/zen_identity.dart';
import 'package:zen_ui_identity/zen_ui_identity.dart';

import 'person_repository.dart';

/// Keeps what one signed-in person's session read, chose and was still waiting for apart from the next
/// person's (ADR-197).
///
/// Everything read through [prudentRepositoryProvider] lives in a provider scope made for the person who
/// is signed in, and is destroyed with it when that person changes: at sign-out, when the session turns
/// out to be over, and when an email link signs someone else in over a running session. The new scope
/// starts with nothing, so there is no earlier answer to show while the first one loads or fails, and an
/// answer that arrives for the old scope finds nowhere to go. Each scope has a repository of its own
/// ([personRepositoryProvider]), so a refused request is not sent again as the next person. A session
/// renewed for the same person keeps its scope and everything in it.
///
/// It sits above the app's `Navigator` (`MaterialApp.builder`), because dialogs, sheets and the pages of
/// a narrow window are routes of that navigator and read the same providers. The session itself, the
/// language, the getting-started guide's stage (ADR-196) and the device's own facilities belong to no
/// person and stay in the scope above.
///
/// The reminders scheduled on the device go too: their text names the person's plans, and it is shown on
/// the lock screen whoever is signed in. The next sign-in schedules them again.
class PersonScope extends ConsumerStatefulWidget {
  const PersonScope({required this.child, super.key});

  final Widget child;

  @override
  ConsumerState<PersonScope> createState() => _PersonScopeState();
}

class _PersonScopeState extends ConsumerState<PersonScope> {
  /// Whether someone whose reminders may be on the device has just left. A launch that finds nobody
  /// signed in does not count: it looks the same when the server could not be reached (jZenDev/jZen#381),
  /// and a person who opened the app offline would lose every reminder.
  static bool _remindersOutliveTheirPerson(AsyncValue<Identity?>? previous, AsyncValue<Identity?> next) {
    if (next.isLoading) return false;
    final before = previous?.value?.id;
    final now = next.value?.id;
    return before != null && before != now;
  }

  void _cancelReminders() {
    // After the frame that replaces the scope: a pass still reading for the last person stands down when
    // its scope goes, and this must be queued behind any it had already started and ahead of the next
    // person's.
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      try {
        await ref.read(reminderNotificationSchedulerProvider).reconcile(const []);
      } on Object catch (error, stack) {
        // Nobody is waiting for it, and signing out does not depend on it. The next pass cancels again.
        logFailure(
          'cancelling the reminders of a person who left failed',
          ZenUnknownError('${error.runtimeType}', stackTrace: stack),
        );
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(identitySessionStoreProvider, (previous, next) {
      if (_remindersOutliveTheirPerson(previous, next)) _cancelReminders();
    });
    // While a sign-out is being answered the session is loading and still names the person, so the scope
    // goes once, when nobody is signed in any more.
    final person = ref.watch(identitySessionStoreProvider.select((session) => session.value?.id));

    return ProviderScope(
      key: ValueKey(person),
      // Made when a screen first asks for it. Overriding it here is also what makes Riverpod keep the
      // providers that depend on it in this scope.
      overrides: [
        prudentRepositoryProvider.overrideWith(
          (_) =>
              ref.read(personRepositoryProvider)?.call(person) ?? ref.read(prudentRepositoryProvider),
        ),
      ],
      child: widget.child,
    );
  }
}
