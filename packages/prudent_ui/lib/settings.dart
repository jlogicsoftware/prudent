import 'dart:async';
import 'dart:developer' as developer;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:zen_ui_widgets/zen_ui_widgets.dart';

import 'account/account_screen.dart';
import 'category/categories_screen.dart';
import 'getting_started/getting_started_screen.dart';
import 'l10n/generated/prudent_localizations.dart';
import 'overview/planned_cash_flow.dart';
import 'plan/plans_screen.dart';
import 'providers.dart';
import 'settings_entries.dart';
import 'settings_session.dart';

/// Each language's own name (autonym), not translated per-locale — a language picker
/// conventionally names every option in itself, so a Polish speaker still finds "Українська"
/// rather than a Polish transliteration of it.
const _languageNames = {'en': 'English', 'uk': 'Українська', 'pl': 'Polski'};

class SettingsScreen extends ConsumerWidget {
  const SettingsScreen({super.key});

  /// Switches the app to [code] and stores it on the device, then, when someone is signed in, tells
  /// the server. The device comes first and never waits on the server: a refused or unreachable
  /// call is reported in a sentence and logged, and the language stays as chosen (ADR-130).
  Future<void> _chooseLanguage(
    BuildContext context,
    WidgetRef ref,
    String code,
  ) async {
    final tell = ref.read(settingsSessionProvider)?.setLanguage;
    final t = PrudentLocalizations.of(context);
    await ref.read(localeProvider.notifier).setLocale(Locale(code));
    if (tell == null) return;
    try {
      await tell(code);
    } catch (error, stack) {
      developer.log(
        'The server did not take the language',
        name: 'prudent',
        level: 1000,
        error: error,
        stackTrace: stack,
      );
      if (context.mounted) showZenMessage(context, t.settingsLanguageNotSent);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final locale = ref.watch(localeProvider);
    final t = PrudentLocalizations.of(context);
    final session = ref.watch(settingsSessionProvider);
    final entries = ref.watch(settingsEntriesProvider);
    final privacyScreen = ref.watch(privacyScreenProvider);

    // Accounts, Categories, Planned transactions, Getting started and Profile open as the detail of this screen (ADR-062): beside it on a
    // wide host, so the navigation sidebar stays, and a full-screen push on a narrow one.
    return ZenDetailHost(
      // The Builder's context sits under the host, which is where showZenDetail looks for it.
      child: Builder(
        builder: (context) => ZenPageScaffold(
          title: t.settingsTitle,
          // The entries scroll when they outgrow the screen (Prudent Local adds three on a phone) and
          // Log Out stays below them, always on screen. It was once the last child of one scrolling
          // column that an IntrinsicHeight stretched to the page; compiled for Android that column
          // measured 46 px shorter than its children on a phone, so the last rows could not be
          // scrolled to.
          body: Column(
            children: [
              Expanded(
                child: SingleChildScrollView(
                  // Full width, so the actions stay centred: a Column is only as wide as its widest child, and
                  // the language select no longer stretches to the edge the way its ListTile did.
                  child: SizedBox(
                    width: double.infinity,
                    child: Column(
                      children: [
                        ZenButton(
                          label: t.accountsTitle,
                          variant: ZenButtonVariant.text,
                          onPressed: () => showZenDetail<void>(
                            context,
                            builder: (_) => const AccountScreen(),
                          ),
                        ),
                        ZenButton(
                          label: t.categoriesTitle,
                          variant: ZenButtonVariant.text,
                          onPressed: () => showZenDetail<void>(
                            context,
                            builder: (_) => const CategoriesScreen(),
                          ),
                        ),
                        ZenButton(
                          label: t.plansTitle,
                          variant: ZenButtonVariant.text,
                          onPressed: () => showZenDetail<void>(
                            context,
                            builder: (_) => const PlansScreen(),
                          ),
                        ),
                        ZenButton(
                          label: t.gettingStartedTitle,
                          variant: ZenButtonVariant.text,
                          onPressed: () => showZenDetail<void>(
                            context,
                            builder: (_) => const GettingStartedScreen(),
                          ),
                        ),
                        for (final entry in entries)
                          ZenButton(
                            label: entry.label(context),
                            variant: ZenButtonVariant.text,
                            onPressed: () => showZenDetail<void>(
                              context,
                              builder: entry.builder,
                            ),
                          ),
                        Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 8,
                          ),
                          child: ZenSelect<String>(
                            label: t.settingsLanguage,
                            items: _languageNames.keys.toList(),
                            itemLabel: (code) => _languageNames[code]!,
                            value: locale.languageCode,
                            // The switch is immediate; a failed write is not swallowed, it reaches the
                            // error zone, because the choice would not survive a restart.
                            onChanged: (code) =>
                                unawaited(_chooseLanguage(context, ref, code)),
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 8,
                          ),
                          child: ZenSwitchRow(
                            label: t.plannedCashFlowToggle,
                            subtitle: t.plannedCashFlowToggleHint(
                              plannedCashFlowDays,
                            ),
                            value: ref.watch(plannedCashFlowVisibleProvider),
                            onChanged: ref
                                .read(plannedCashFlowVisibleProvider.notifier)
                                .set,
                          ),
                        ),
                        if (session != null)
                          ZenButton(
                            label: t.settingsProfile,
                            variant: ZenButtonVariant.text,
                            onPressed: () => showZenDetail<void>(
                              context,
                              builder: session.profileBuilder,
                            ),
                          ),
                        ZenButton(
                          label: t.settingsPrivacy,
                          variant: ZenButtonVariant.text,
                          onPressed: () => showZenDetail<void>(
                            context,
                            builder: privacyScreen,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              if (session != null)
                ZenButton(
                  label: t.settingsLogOut,
                  variant: ZenButtonVariant.text,
                  onPressed: session.signOut,
                ),
            ],
          ),
        ),
      ),
    );
  }
}
