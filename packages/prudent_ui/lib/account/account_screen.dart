import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:zen_ui_widgets/zen_ui_widgets.dart';

import '../l10n/generated/prudent_localizations.dart';
import '../popup.dart';
import 'account_list.dart';
import '../imports/import_statement_screen.dart';
import 'add_account_form.dart';

class AccountScreen extends ConsumerWidget {
  const AccountScreen({super.key});

  static const routeName = '/account';

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return ZenPageScaffold(
      title: PrudentLocalizations.of(context).accountsTitle,
      actions: [
        ZenIconButton(
          icon: Icons.upload_file,
          label: PrudentLocalizations.of(context).importStatementTooltip,
          onPressed:
              () => showZenDetail<void>(
                context,
                builder: (_) => const ImportStatementScreen(),
              ),
        ),
        Popup(
          icon: Icons.add,
          label: PrudentLocalizations.of(context).addAccountTooltip,
          popupBody: addAccountForm(ref),
        ),
      ],
      body: const AccountList(),
    );
  }
}
