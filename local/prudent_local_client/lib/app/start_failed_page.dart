import 'package:material_ui/material_ui.dart';
import 'package:zen_core/zen_core.dart';
import 'package:zen_ui_widgets/zen_ui_widgets.dart';

import '../core/protect_store_directory.dart';
import '../l10n/generated/local_localizations.dart';
import '../widgets/confirm_step.dart';
import 'erase_and_start.dart';

/// The body of [StartFailedApp]: what went wrong, what to do, and the way out the platform allows.
class StartFailedPage extends StatefulWidget {
  const StartFailedPage({
    super.key,
    required this.error,
    required this.onRetry,
    this.onErase,
    required this.isLinux,
  });

  final ZenError error;
  final VoidCallback onRetry;

  /// Erases this device's copy after a question, then opens again; null when erasing would not help
  /// (the store opened, only the device's secret storage did not answer), and then nothing that
  /// erases is offered. Nor is it offered when iOS Data Protection could not be set: the data is not
  /// what is wrong. A failure is said here, in a sentence, and is not treated as done.
  final Future<ZenResult<void>> Function()? onErase;
  final bool isLinux;

  @override
  State<StartFailedPage> createState() => _StartFailedPageState();
}

class _StartFailedPageState extends State<StartFailedPage> {
  /// True from the tap on the erase button until the question was declined or the erase and the
  /// start that follows it have answered. A second tap in that time would open a second question,
  /// or erase and start twice and open a second app over the first. It is set in the tap's own
  /// frame, before the question's first one, so two quick taps cannot both get through.
  bool _busy = false;

  /// True only while the erase and the start run: the button's spinner. Showing one behind the
  /// question would animate for as long as the question is open.
  bool _erasing = false;

  Future<void> _erase(
    LocalLocalizations t,
    Future<ZenResult<void>> Function() erase,
  ) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final go = await confirmStep(
        context,
        question: t.startFailedEraseConfirm,
        action: t.erase,
        cancel: t.cancel,
      );
      if (!go || !mounted) return;
      setState(() => _erasing = true);
      final erased = await erase();
      // After a success the app has been started again and this page is gone.
      if (erased case ZenFailure(:final error) when mounted) {
        // An erase that went through is never reported as one that did not: the person's next step
        // differs (close and reopen, against try again).
        showZenMessage(
          context,
          error.internalData?['code'] == startAfterEraseFailedCode
              ? t.startFailedStartAfterEraseFailed
              : t.startFailedEraseFailed,
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _erasing = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = LocalLocalizations.of(context);
    final theme = Theme.of(context);
    final error = widget.error;
    final unprotected = error.internalData?['code'] == dataProtectionFailedCode;
    final erase = unprotected ? null : widget.onErase;
    return ZenPageScaffold(
      title: t.appTitle,
      body: ListView(
        padding: const EdgeInsets.all(24),
        children: [
          Semantics(
            header: true,
            child: Text(t.startFailedTitle, style: theme.textTheme.titleLarge),
          ),
          const SizedBox(height: 12),
          Text(unprotected ? t.startFailedProtection : t.startFailedBody),
          const SizedBox(height: 12),
          if (widget.isLinux)
            Text(t.startFailedLinux)
          else if (erase != null)
            Text(t.startFailedRestored),
          const SizedBox(height: 12),
          // The store's error names files and classes, never what they hold (ADR-100 T21).
          Text(
            t.startFailedDetail(error.message),
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 24),
          ZenButton(
            label: t.startFailedRetry,
            onPressed: _busy ? null : widget.onRetry,
          ),
          if (!widget.isLinux && erase != null) ...[
            const SizedBox(height: 8),
            ZenButton(
              label: t.startFailedErase,
              variant: ZenButtonVariant.text,
              isLoading: _erasing,
              onPressed: _busy ? null : () => _erase(t, erase),
            ),
          ],
        ],
      ),
    );
  }
}
