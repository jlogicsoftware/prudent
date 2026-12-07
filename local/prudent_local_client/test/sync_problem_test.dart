// Why sync is off is told in the person's language and never in the error's own English text
// (ADR-162, ADR-147; jlogicsoftware/prudent#278, the nit of #269 about `LocalSession._restartSync`). The
// transport's and jZen's refusals are English and written for whoever builds the app; the session
// keeps only their kind and logs the rest.
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prudent_local_client/core/local_session.dart';
import 'package:prudent_local_client/core/sync_problem.dart';
import 'package:prudent_local_client/l10n/generated/local_localizations.dart';
import 'package:prudent_local_client/widgets/shared_folder_controls.dart';
import 'package:prudent_local_client/widgets/sync_status_slot.dart';
import 'package:prudent_ui/home_shell.dart';
import 'package:zen_core/zen_core.dart';
import 'package:zen_store/zen_store.dart';
import 'package:zen_ui_lock/zen_ui_lock.dart';
import 'package:zen_ui_widgets/zen_ui_widgets.dart';

import 'support/local_app_harness.dart';
import 'support/test_picker_copies.dart';

/// Words only an English reader gets; none may reach a Polish or Ukrainian screen.
const _english = 'Build without --dart-define=ZEN_SYNC (English detail)';

/// A start failure as jZen shapes it: [code] under `internalData`.
ZenError _failure(String code) =>
    ZenUnknownError(_english, internalData: {'code': code});

/// One failure for each kind of problem.
final _byKind = {
  SyncProblem.refusedByBuild: _failure(ZenSyncStartCode.refusedByBuild),
  SyncProblem.keyDamaged: _failure(ZenSyncStartCode.keyInvalid),
  SyncProblem.unavailable: _failure(ZenSyncStartCode.unavailable),
  SyncProblem.couldNotStart: const ZenUnknownError(_english),
};

String _sentence(LocalLocalizations t, SyncProblem problem) =>
    switch (problem) {
      SyncProblem.refusedByBuild => t.syncRefusedByBuild,
      SyncProblem.keyDamaged => t.syncKeyDamaged,
      SyncProblem.unavailable => t.syncUnavailable,
      SyncProblem.couldNotStart => t.syncCouldNotStart,
    };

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

  test('every start code of jZen has a kind, and the error class does not decide it', () {
    const expected = {
      ZenSyncStartCode.refusedByBuild: SyncProblem.refusedByBuild,
      ZenSyncStartCode.cloudKitNotEntitled: SyncProblem.refusedByBuild,
      ZenSyncStartCode.keyInvalid: SyncProblem.keyDamaged,
      ZenSyncStartCode.unavailable: SyncProblem.unavailable,
      ZenSyncStartCode.needsFolder: SyncProblem.couldNotStart,
    };
    // A code jZen adds later fails here until it is given a kind and, if need be, a sentence.
    expect(expected.keys.toSet(), ZenSyncStartCode.all);
    for (final MapEntry(key: code, value: kind) in expected.entries) {
      expect(SyncProblem.of(_failure(code)), kind, reason: code);
    }
    expect(
      SyncProblem.of(const ZenValidationError(_english)),
      SyncProblem.couldNotStart,
    );
  });

  test('a failed start leaves its kind on the session and no transport', () async {
    final session = await open(_failure(ZenSyncStartCode.keyInvalid));
    addTearDown(session.shutDown);
    expect(session.syncProblem, SyncProblem.keyDamaged);
    expect(session.transport, isNull);
  });

  // Without this the person is told to pair again and offered nothing to press: a damaged key is
  // still a key to the screen, which would offer only to show it to another device.
  for (final (code, damaged) in [
    (ZenSyncStartCode.keyInvalid, true),
    (ZenSyncStartCode.unavailable, false),
  ]) {
    testWidgets('a kept key with $code: pairing again is offered: $damaged', (
      tester,
    ) async {
      final session = (await tester.runAsync(() async {
        final opened = await open(_failure(code));
        await opened.adoptSyncKey(List.filled(5, 1));
        return opened;
      }))!;
      addTearDown(() => tester.runAsync(session.shutDown));
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: [
            ...LocalLocalizations.localizationsDelegates,
            ...GlobalMaterialLocalizations.delegates,
            zenWidgetsLocaleDelegate,
          ],
          home: Scaffold(
            body: SingleChildScrollView(
              child: SharedFolderControls(session: session),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final t = await LocalLocalizations.delegate.load(const Locale('en'));
      final paired = damaged ? findsOneWidget : findsNothing;
      expect(find.text(t.syncJoin), paired);
      expect(find.text(t.syncFirstDevice), paired);
      expect(
        find.text(t.syncAddDevice),
        damaged ? findsNothing : findsOneWidget,
      );
    });
  }

  // Seen on a phone: the banner above the shell was drawn under the status bar's clock and icons,
  // and the shell below it padded for the status bar a second time.
  testWidgets('the banner starts below the status bar, and the shell right under it', (
    tester,
  ) async {
    final session = (await tester.runAsync(
      () => open(_failure(ZenSyncStartCode.unavailable)),
    ))!;
    addTearDown(() => tester.runAsync(session.shutDown));
    tester.view.padding = const FakeViewPadding(top: 40);
    await LocalAppHarness.pump(tester, session, size: const Size(400, 800));

    final banner = tester.getRect(find.byType(SyncStatusSlot));
    expect(banner.height, greaterThan(0));
    expect(banner.top, 40);
    final shell = find.byType(HomeShell);
    expect(tester.getRect(shell).top, banner.bottom);
    expect(MediaQuery.paddingOf(tester.element(shell)).top, 0);
  });

  for (final locale in LocalLocalizations.supportedLocales) {
    for (final MapEntry(key: problem, value: error) in _byKind.entries) {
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
          final expected = _sentence(t, problem);
          expect(find.text(expected), findsOneWidget);
          expect(find.textContaining('dart-define'), findsNothing);
          expect(find.textContaining('English detail'), findsNothing);
        },
      );
    }
  }

  test('Polish and Ukrainian have their own wording for every kind', () async {
    final en = await LocalLocalizations.delegate.load(const Locale('en'));
    for (final code in ['uk', 'pl']) {
      final t = await LocalLocalizations.delegate.load(Locale(code));
      for (final problem in SyncProblem.values) {
        expect(
          _sentence(t, problem),
          isNot(_sentence(en, problem)),
          reason: '$code $problem',
        );
      }
    }
  });
}
