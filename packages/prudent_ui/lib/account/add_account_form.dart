import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../providers.dart';
import 'account_new.dart';

/// The form that adds an account, wired to the accounts list. One place, because the Accounts
/// page's add button and the empty states that offer the same action open the same form.
Widget addAccountForm(WidgetRef ref) => AccountNew(
  onAddAccount: (request) => ref.read(accountsProvider.notifier).addAccount(request),
);
