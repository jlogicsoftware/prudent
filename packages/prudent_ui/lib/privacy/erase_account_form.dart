import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:zen_core/zen_core.dart';
import 'package:zen_ui_widgets/zen_ui_widgets.dart';

import '../form_error_text.dart';
import '../heading.dart';
import '../l10n/generated/prudent_localizations.dart';
import '../log_failure.dart';
import 'erase_account_error.dart';
import 'privacy_actions.dart';

/// The last step before everything is deleted: it says what will go and asks the person to type the
/// address they sign in with (M0, jlogicsoftware/prudent#48, ADR-071).
///
/// The address is checked by the server, not here: it is the one that knows it. A refusal leaves the
/// form open with a localized sentence about it ([eraseAccountErrorText]). On success the form does
/// not close itself: the session ends, and the app that shows it must then close it along with every
/// other route above its sign-in page (`client/lib/app_root.dart`).
class EraseAccountForm extends ConsumerStatefulWidget {
  const EraseAccountForm({super.key});

  @override
  ConsumerState<EraseAccountForm> createState() => _EraseAccountFormState();
}

class _EraseAccountFormState extends ConsumerState<EraseAccountForm> {
  final _email = TextEditingController();
  ZenError? _failure;
  bool _erasing = false;

  @override
  void dispose() {
    _email.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    setState(() {
      _erasing = true;
      _failure = null;
    });
    try {
      await ref.read(privacyActionsProvider).erase(_email.text.trim());
    } on ZenError catch (error) {
      logFailure('Erasing the account failed.', error);
      if (!mounted) return;
      setState(() {
        _erasing = false;
        _failure = error;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = PrudentLocalizations.of(context);
    final theme = Theme.of(context);

    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Heading(t.privacyEraseTitle, style: theme.textTheme.titleLarge),
          const SizedBox(height: 8),
          Text(t.privacyEraseBody, style: theme.textTheme.bodyMedium),
          const SizedBox(height: 16),
          ZenTextField(
            label: t.privacyEraseEmailField,
            controller: _email,
            keyboardType: TextInputType.emailAddress,
            autofillHints: const [AutofillHints.email],
            onChanged: (_) => setState(() {}),
          ),
          if (_failure != null) ...[
            FormErrorText(eraseAccountErrorText(t, _failure!)),
          ],
          const SizedBox(height: 24),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              ZenButton(
                label: t.cancel,
                variant: ZenButtonVariant.text,
                onPressed: _erasing ? null : () => Navigator.pop(context),
              ),
              const SizedBox(width: 8),
              ZenButton(
                label: t.privacyEraseConfirm,
                isLoading: _erasing,
                onPressed: _email.text.trim().isEmpty ? null : _submit,
              ),
            ],
          ),
        ],
      ),
    );
  }
}
