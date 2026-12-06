import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:zen_ui_widgets/zen_ui_widgets.dart';

import 'package:prudent_proto/generated/prudent/v1/accounts.pb.dart';
import '../heading.dart';
import '../empty_state_view.dart';
import 'add_account_form.dart';
import '../l10n/generated/prudent_localizations.dart';
import '../load_error_view.dart';
import '../providers.dart';
import 'account_tile.dart';

class AccountList extends ConsumerWidget {
  const AccountList({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final accountsAsync = ref.watch(accountsProvider);
    final t = PrudentLocalizations.of(context);

    return accountsAsync.when(
      loading: () => const Center(child: ZenProgressIndicator()),
      error:
          (error, stack) => LoadErrorView(
            message: t.accountsLoadError,
            error: error,
            stackTrace: stack,
            onRetry: () => ref.invalidate(accountsProvider),
          ),
      data: (accounts) {
        if (accounts.isEmpty) {
          return EmptyStateView(
            message: t.accountsEmpty,
            actionLabel: t.addAccountTooltip,
            onAction:
                () => showAdaptivePresentation<void>(context, builder: (_) => addAccountForm(ref)),
          );
        }

        final cardsAccounts =
            accounts
                .where(
                  (a) =>
                      a.type == AccountType.ACCOUNT_TYPE_CARD ||
                      a.type == AccountType.ACCOUNT_TYPE_CASH,
                )
                .toList();
        final otherAccounts =
            accounts
                .where(
                  (a) =>
                      a.type != AccountType.ACCOUNT_TYPE_CARD &&
                      a.type != AccountType.ACCOUNT_TYPE_CASH,
                )
                .toList();

        return ListView(
          children: [
            if (cardsAccounts.isNotEmpty) ...[
              Padding(
                padding: const EdgeInsets.all(16.0),
                child: Heading(
                  t.accountsBanksAndCards,
                  style: Theme.of(context).textTheme.headlineSmall,
                ),
              ),
              for (final account in cardsAccounts)
                AccountTile(account, key: ValueKey(account.id)),
            ],
            if (otherAccounts.isNotEmpty) ...[
              Padding(
                padding: const EdgeInsets.all(16.0),
                child: Heading(
                  t.accountsOther,
                  style: Theme.of(context).textTheme.headlineSmall,
                ),
              ),
              for (final account in otherAccounts)
                AccountTile(account, key: ValueKey(account.id)),
            ],
          ],
        );
      },
    );
  }
}
