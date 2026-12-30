import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../getting_started/getting_started_providers.dart';
import '../providers.dart';
import 'account_new.dart';

/// The form that adds an account, wired to the accounts list. One place, because the Accounts
/// page's add button and the empty states that offer the same action open the same form.
///
/// The first account, wherever it is added, keeps the getting-started guide on Overview for the
/// steps after it. An account that arrives any other way (a sync, a move) does not pass here, so
/// those people are not guided (ADR-196).
Widget addAccountForm(WidgetRef ref) => AccountNew(
  onAddAccount: (request) async {
    // Read before the wait: the screen that opened the form may be gone after it.
    final beginGuide = ref.read(gettingStartedProvider.notifier).beginning();
    final first = ref.read(accountsProvider).value?.isEmpty ?? false;
    await ref.read(accountsProvider.notifier).addAccount(request);
    // Not awaited: the account is saved, and a preference that could not be written must not be
    // reported in the form as an account that was not. It reaches the error zone.
    if (first) unawaited(beginGuide());
  },
);
