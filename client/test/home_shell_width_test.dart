import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prudent_ui/content_width.dart';
import 'package:prudent_proto/generated/prudent/v1/accounts.pb.dart';
import 'package:prudent_proto/generated/prudent/v1/settings.pb.dart';
import 'package:prudent_ui/getting_started/getting_started_providers.dart';
import 'package:prudent_ui/getting_started/getting_started_stage.dart';
import 'package:prudent_ui/getting_started/getting_started_store.dart';
import 'package:prudent_ui/home_shell.dart';
import 'package:prudent_ui/l10n/generated/prudent_localizations.dart';
import 'package:prudent_ui/notification/notification_providers.dart';
import 'package:prudent_ui/notification/reminder_notification_outcome.dart';
import 'package:prudent_ui/providers.dart';
import 'package:zen_ui_navigation/zen_ui_navigation.dart';
import 'package:zen_ui_widgets/zen_ui_widgets.dart';

class _Accounts extends AccountsNotifier {
  @override
  Future<List<Account>> build() async => [];
}

class _Settings extends SettingsNotifier {
  @override
  Future<Settings> build() async => Settings();
}

void main() {
  for (final width in [400.0, 1600.0]) {
    testWidgets('shell bounds its page body at $width', (tester) async {
      tester.view.physicalSize = Size(width, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            accountsProvider.overrideWith(_Accounts.new),
            settingsProvider.overrideWith(_Settings.new),
            // The plain empty page: what is measured is the shell, not the guide.
            gettingStartedStoreProvider.overrideWithValue(
              InMemoryGettingStartedStore(GettingStartedStage.hidden),
            ),
            reminderNotificationSyncProvider.overrideWith(
              (ref) async => const ReminderNotificationResult(
                ReminderNotificationOutcome.unsupported,
              ),
            ),
          ],
          child: MaterialApp(
            localizationsDelegates: [
              ...PrudentLocalizations.localizationsDelegates,
              ...GlobalMaterialLocalizations.delegates,
              zenWidgetsLocaleDelegate,
              navigationLocaleDelegate,
            ],
            supportedLocales: PrudentLocalizations.supportedLocales,
            home: const HomeShell(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final body = find.byType(ZenContentWidth).first;
      final content =
          find.descendant(of: body, matching: find.byType(Center)).first;
      final available = tester.getSize(body).width;
      final actual = tester.getSize(content).width;
      expect(
        actual,
        closeTo(width == 400 ? available - 32 : prudentContentMaxWidth, 0.1),
      );
      expect(tester.takeException(), isNull);
    });
  }
}
