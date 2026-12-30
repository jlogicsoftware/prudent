import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:zen_identity/zen_identity.dart';
import 'package:zen_ui_identity/zen_ui_identity.dart';

import 'auth/auth_flow.dart';
import 'auth/person_scope.dart';
import 'package:prudent_ui/getting_started/getting_started_providers.dart';
import 'package:prudent_ui/home_shell.dart';
import 'package:prudent_ui/privacy/picker_copies.dart';
import 'package:prudent_ui/splash_screen.dart';

/// Routes on the identity session: anonymous -> the auth flow, a forced password reset -> the
/// set-password screen, authenticated -> the home shell.
///
/// Leaving the signed-in state also closes every route above this one, and so does the reset gate
/// going up. A dialog, a sheet and, on a phone, where a tab has no navigator of its own, a pushed
/// page are routes of the root navigator: swapping the shell under them would leave them over the
/// sign-in page, as the confirmation of "Delete my data" was left, still spinning, or over the
/// set-password screen. They are closed without asking, so a confirmation still waiting counts as
/// not given, and an open statement import stays on the server among the unfinished ones unless its
/// commit was already sent.
///
/// An email link can sign another person in over a running session. The first one's routes are closed
/// then too, and the shell is built anew, so the tab, the month and the page they had open are not the
/// next person's. What they had read goes with their [PersonScope].
///
/// The getting-started guide ends with the session it was started in (ADR-196): the next person to
/// sign in on this device may have had accounts for years.
///
/// Once per launch, signed in or not, it removes the copies a file dialog left behind: those of a
/// launch that ended with a dialog open, and of an earlier build (ADR-138).
class AppRoot extends ConsumerStatefulWidget {
  const AppRoot({super.key});

  @override
  ConsumerState<AppRoot> createState() => _AppRootState();
}

class _AppRootState extends ConsumerState<AppRoot> {
  @override
  void initState() {
    super.initState();
    // Nothing waits on it: no dialog can be open before the first screen is, and a failure is logged
    // where it happens and tried again at the next pick or launch.
    unawaited(const PickerCopies().remove());
  }

  /// Whoever is signed in now; nobody while the session is still being found out or ended.
  static IdentityId? _person(AsyncValue<Identity?>? session) =>
      session == null || session.isLoading ? null : session.value?.id;

  /// Whether [next] is, or may be, someone other than the person of [previous]. Three ways: nobody is
  /// signed in, which is also how a session that ran out while the app was closed shows itself; an
  /// email link opened in the running app signed another person in over the first; or the app was
  /// opened by an email link (the web), which never says who was signed in before it.
  bool _personMayHaveChanged(AsyncValue<Identity?>? previous, AsyncValue<Identity?> next) {
    if (next.isLoading) return false;
    final now = next.value;
    if (now == null) return true;
    final before = previous?.value;
    return before == null ? ref.read(authLinkProvider).hasCredential : before.id != now.id;
  }

  void _closeRoutesAbove() => Navigator.of(context).popUntil((route) => route.isFirst);

  @override
  Widget build(BuildContext context) {
    ref.listen(identitySessionStoreProvider, (previous, next) {
      final before = _person(previous);
      if (before != null && before != _person(next)) _closeRoutesAbove();
      // Not awaited: signing out does not depend on a preference. A failed write reaches the error zone.
      if (_personMayHaveChanged(previous, next)) {
        unawaited(ref.read(gettingStartedProvider.notifier).end());
      }
    });
    // A recovery link opened in a running app raises the gate while the session stays signed in, so
    // the listener above does not act. It takes a listener, not the watch below: under an opaque
    // page this widget's watches are paused (Riverpod follows TickerMode), and it would not even
    // rebuild into the set-password screen.
    ref.listen(passwordResetRequiredProvider, (_, raised) {
      if (raised) _closeRoutesAbove();
    });
    final session = ref.watch(identitySessionStoreProvider);

    return session.when(
      loading: () => const SplashScreen(),
      error: (_, _) => const AuthFlow(),
      data: (identity) {
        if (identity == null) return const AuthFlow();
        if (ref.watch(passwordResetRequiredProvider)) return const SetPasswordScreen();
        return HomeShell(key: ValueKey(identity.id));
      },
    );
  }
}
