import 'dart:developer' as developer;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:zen_core/zen_core.dart';
import 'package:zen_ui_widgets/zen_ui_widgets.dart';

import '../l10n/generated/prudent_localizations.dart';
import '../log_failure.dart';
import 'erase_account_form.dart';
import 'export_error.dart';
import 'export_file_saver.dart';
import 'privacy_actions.dart';

/// What Prudent keeps, and the two things a person can do about it: take a copy of all of it, and
/// delete all of it (M0, jlogicsoftware/prudent#48, ADR-071). The full policy is
/// `docs/privacy-policy.md`; the three paragraphs here are what a person needs before pressing
/// either button.
///
/// The copy goes to the clipboard as readable JSON, or, where the platform can, to a file the person
/// chooses (unit 10a, ADR-110, ADR-117), on every platform. The file is the way to carry the data to
/// Prudent Local (ADR-103); it is not encrypted and the screen says so before the button, not after
/// it.
class PrivacyScreen extends ConsumerStatefulWidget {
  const PrivacyScreen({super.key});

  @override
  ConsumerState<PrivacyScreen> createState() => _PrivacyScreenState();
}

class _PrivacyScreenState extends ConsumerState<PrivacyScreen> {
  bool _exporting = false;

  Future<void> _export(PrudentLocalizations t) async {
    setState(() => _exporting = true);
    String message;
    try {
      final actions = ref.read(privacyActionsProvider);
      final json = await actions.exportJson();
      if (actions.personLeft) return;
      await Clipboard.setData(ClipboardData(text: json));
      message = t.privacyExportDone;
    } on ZenError catch (error) {
      logFailure('Copying the export failed.', error);
      message = exportErrorText(t, error);
    } finally {
      // Whatever was thrown, the button stops spinning; an Error that is not handled above still
      // propagates after this.
      if (mounted) setState(() => _exporting = false);
    }
    if (!mounted) return;
    showZenMessage(context, message);
  }

  Future<void> _save(PrudentLocalizations t) async {
    setState(() => _exporting = true);
    String? message;
    try {
      final actions = ref.read(privacyActionsProvider);
      final file = await actions.exportFile();
      if (!mounted || actions.personLeft) return;
      final saved = await ref.read(exportFileSaverProvider)(file.name, file.bytes);
      // A browser download is not a save the person chose the place of, so it is worded as one.
      final byDownload = ref.read(exportFileSavedByDownloadProvider);
      message = !saved
          ? null
          : (byDownload ? t.privacyExportDownloadDone : t.privacyExportSaveDone);
    } on ZenError catch (error) {
      logFailure('Making the export file failed.', error);
      message = exportErrorText(t, error);
    } on Exception catch (error, stack) {
      // The platform refused the write (a ZenSaveFileError), or building the file failed. Say so;
      // the details go to the log, not the screen.
      developer.log('saving the export failed', error: error, stackTrace: stack);
      message = t.privacyExportSaveFailed;
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
    if (!mounted) return;
    if (message != null) showZenMessage(context, message);
  }

  @override
  Widget build(BuildContext context) {
    final t = PrudentLocalizations.of(context);
    final theme = Theme.of(context);

    return ZenPageScaffold(
      title: t.privacyTitle,
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text(t.privacyPolicyStored, style: theme.textTheme.bodyLarge),
          const SizedBox(height: 12),
          Text(t.privacyPolicyRights, style: theme.textTheme.bodyLarge),
          const SizedBox(height: 12),
          Text(t.privacyPolicyLimits, style: theme.textTheme.bodyLarge),
          const SizedBox(height: 24),
          Text(t.privacyExportSaveWarning, style: theme.textTheme.bodyMedium),
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerLeft,
            child: ZenButton(
              label: t.privacyExportSaveAction,
              variant: ZenButtonVariant.secondary,
              isLoading: _exporting,
              onPressed: () => _save(t),
            ),
          ),
          const SizedBox(height: 16),
          Text(t.privacyExportHint, style: theme.textTheme.bodyMedium),
          const SizedBox(height: 4),
          Text(t.privacyExportCopyWarning, style: theme.textTheme.bodySmall),
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerLeft,
            child: ZenButton(
              label: t.privacyExportAction,
              variant: ZenButtonVariant.secondary,
              isLoading: _exporting,
              onPressed: () => _export(t),
            ),
          ),
          const SizedBox(height: 24),
          Align(
            alignment: Alignment.centerLeft,
            child: ZenButton(
              label: t.privacyEraseAction,
              variant: ZenButtonVariant.secondary,
              onPressed:
                  () => showAdaptivePresentation<void>(
                    context,
                    builder: (_) => const EraseAccountForm(),
                  ),
            ),
          ),
        ],
      ),
    );
  }
}
