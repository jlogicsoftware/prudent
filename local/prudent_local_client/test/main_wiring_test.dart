// What `main` itself puts together, which no test that builds its own overrides can see: the
// getting-started guide's stage is read from the device (jlogicsoftware/prudent#78, ADR-196).
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prudent_local_client/app/local_providers.dart';
import 'package:prudent_local_client/app/prudent_local_app.dart';
import 'package:prudent_local_client/main.dart' as app;
import 'package:prudent_ui/getting_started/getting_started_providers.dart';
import 'package:prudent_ui/getting_started/getting_started_stage.dart';
import 'package:prudent_ui/getting_started/shared_preferences_getting_started_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('main starts the app with the stage this device remembers', (tester) async {
    SharedPreferences.setMockInitialValues({
      SharedPreferencesGettingStartedStore.key: GettingStartedStage.hidden.name,
    });
    final root = Directory.systemTemp.createTempSync('prudent_local_main');
    addTearDown(() => tester.runAsync(() => root.delete(recursive: true)));
    final secrets = <String, String>{};
    final messenger = tester.binding.defaultBinaryMessenger;
    void answer(String channel, Future<Object?> Function(MethodCall call) handler) {
      final mocked = MethodChannel(channel);
      messenger.setMockMethodCallHandler(mocked, handler);
      addTearDown(() => messenger.setMockMethodCallHandler(mocked, null));
    }

    answer(
      'plugins.flutter.io/path_provider',
      (call) async => '${root.path}/${call.method}',
    );
    answer('plugins.it_nomads.com/flutter_secure_storage', (call) async {
      final arguments = call.arguments as Map;
      final key = arguments['key'] as String?;
      switch (call.method) {
        case 'read':
          return secrets[key];
        case 'write':
          secrets[key!] = arguments['value'] as String;
        case 'delete':
          secrets.remove(key);
      }
      return null;
    });

    await tester.runAsync(app.main);
    await tester.pump();

    final container = ProviderScope.containerOf(tester.element(find.byType(PrudentLocalApp)));
    expect(container.read(gettingStartedProvider), GettingStartedStage.hidden);

    final session = container.read(localSessionProvider);
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(session.shutDown);
  });
}
