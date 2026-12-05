// Why sync is off is told in the person's language and never in the error's own English text
// (ADR-161, ADR-147; jlogicsoftware/prudent#278, the nit of #269 about `LocalSession._restartSync`). The
// transport's and jZen's refusals are English and written for whoever builds the app; the session
// keeps only their kind and logs the rest.
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prudent_local_client/core/local_session.dart';
import 'package:prudent_local_client/core/sync_problem.dart';
import 'package:prudent_local_client/l10n/generated/local_localizations.dart';
import 'package:prudent_local_client/widgets/sync_status_slot.dart';
import 'package:zen_core/zen_core.dart';
import 'package:zen_ui_lock/zen_ui_lock.dart';

import 'support/test_picker_copies.dart';

/// Words only an English reader gets; none may reach a Polish or Ukrainian screen.
const _english = 'Build without --dart-define=ZEN_SYNC (English detail)';

void main() {
  late Directory root;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('prudent_local_sync_problem');
  });

  tearDown(() async {
    await root.delete(recursive: true);
  });

  Future<LocalSession> open(ZenError error) async {
    final opened = await LocalSession.open(
      directory: Directory('${root.path}/prudent_local'),
      dataDirectory: root,
      deviceName: 'Phone',
      storeKey: List.filled(32, 7),
      secrets: ZenMemoryLockStorage(),
      start: (store, {required folder, required syncKey}) async =>
          ZenResult.err(error),
      pickerCopies: testPickerCopies(root),
    );
    return opened.dataOrNull!;
  }

  test('a refusal of the build and any other failure are told apart', () async {
    final refused = await open(const ZenValidationError(_english));
    addTearDown(refused.shutDown);
    expect(refused.syncProblem, SyncProblem.refusedByBuild);
    expect(refused.transport, isNull);

    final failed = await open(const ZenUnknownError(_english));
    addTearDown(failed.shutDown);
    expect(failed.syncProblem, SyncProblem.couldNotStart);
  });

  for (final locale in LocalLocalizations.supportedLocales) {
    for (final (problem, error) in [
      (SyncProblem.refusedByBuild, const ZenValidationError(_english)),
      (SyncProblem.couldNotStart, const ZenUnknownError(_english)),
    ]) {
      testWidgets(
        '${locale.languageCode}: $problem is a sentence of that language, never the error text',
        (tester) async {
          final session = (await tester.runAsync(() => open(error)))!;
          addTearDown(() => tester.runAsync(session.shutDown));
          await tester.pumpWidget(
            Directionality(
              textDirection: TextDirection.ltr,
              child: Localizations(
                locale: locale,
                delegates: LocalLocalizations.localizationsDelegates,
                child: SyncStatusSlot(session: session),
              ),
            ),
          );
          // The localizations load asynchronously; the delegates are synchronous futures.
          await tester.pump();
          final t = await LocalLocalizations.delegate.load(locale);
          final expected = switch (problem) {
            SyncProblem.refusedByBuild => t.syncRefusedByBuild,
            SyncProblem.couldNotStart => t.syncCouldNotStart,
          };
          expect(find.text(expected), findsOneWidget);
          expect(find.textContaining('dart-define'), findsNothing);
          expect(find.textContaining('English detail'), findsNothing);
        },
      );
    }
  }

  test('Polish and Ukrainian have their own wording for both kinds', () async {
    final en = await LocalLocalizations.delegate.load(const Locale('en'));
    for (final code in ['uk', 'pl']) {
      final t = await LocalLocalizations.delegate.load(Locale(code));
      expect(t.syncRefusedByBuild, isNot(en.syncRefusedByBuild), reason: code);
      expect(t.syncCouldNotStart, isNot(en.syncCouldNotStart), reason: code);
    }
  });
}
