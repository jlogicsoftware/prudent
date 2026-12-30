// What `main` itself puts together, which no test that builds its own overrides can see: the
// getting-started guide's stage is read from the device (jlogicsoftware/prudent#78, ADR-196), and
// there is no repository but each person's own (jlogicsoftware/prudent#421, ADR-197).
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prudent/app.dart';
import 'package:prudent/auth/person_repository.dart';
import 'package:prudent/main.dart' as app;
import 'package:prudent_ui/getting_started/getting_started_providers.dart';
import 'package:prudent_ui/getting_started/getting_started_stage.dart';
import 'package:prudent_ui/getting_started/shared_preferences_getting_started_store.dart';
import 'package:prudent_ui/providers.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('main starts with the stage of this device and a repository for each person', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      SharedPreferencesGettingStartedStore.key: GettingStartedStage.hidden.name,
    });
    // The platform has nothing for the app: no stored session, no link, no directory.
    for (final channel in [
      'plugins.it_nomads.com/flutter_secure_storage',
      'com.llfbandit.app_links/messages',
      'com.llfbandit.app_links/events',
      'plugins.flutter.io/path_provider',
    ]) {
      final mocked = MethodChannel(channel);
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(mocked, (_) async => null);
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(mocked, null),
      );
    }

    await tester.runAsync(() async {
      app.main();
      await Future<void>.delayed(const Duration(seconds: 1));
    });
    await tester.pump();

    final container = ProviderScope.containerOf(tester.element(find.byType(PrudentApp)));
    expect(container.read(gettingStartedProvider), GettingStartedStage.hidden);
    // A repository for each person, and none outside a person's scope (ADR-197).
    final forPerson = container.read(personRepositoryProvider)!;
    expect(forPerson(null), isNot(same(forPerson(null))));
    expect(() => container.read(prudentRepositoryProvider), throwsA(anything));
  });
}
