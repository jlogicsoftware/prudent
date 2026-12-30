// The erase offered on the start-failure page (ADR-100 T9, T10) is checked, not assumed: a failed
// erase is said to the person and the app is not started again over the files that are left
// (jlogicsoftware/prudent#321).
import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prudent_local_client/app/erase_and_start.dart';
import 'package:prudent_local_client/app/start_failed_app.dart';
import 'package:prudent_local_client/app/start_failed_page.dart';
import 'package:prudent_local_client/l10n/generated/local_localizations.dart';
import 'package:prudent_ui/getting_started/persisted_getting_started.dart';
import 'package:prudent_ui/getting_started/shared_preferences_getting_started_store.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zen_ui_widgets/zen_ui_widgets.dart';
import 'package:zen_core/zen_core.dart';

void main() {
  // The erase also ends the getting-started guide, which this device remembers in its preferences.
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('eraseAndStart', () {
    test('a failed erase is returned and nothing is started', () async {
      var started = 0;
      final result = await eraseAndStart(
        directory: () async => _UndeletableDirectory(),
        start: () async => started++,
      );
      expect(result, isA<ZenFailure<void>>());
      expect(started, 0, reason: 'the app must not open over what is left');
    });

    test('a store directory that cannot be found is a failed erase', () async {
      var started = 0;
      final result = await eraseAndStart(
        directory: () async => throw const FileSystemException('no directory'),
        start: () async => started++,
      );
      expect(result, isA<ZenFailure<void>>());
      expect(started, 0);
    });

    test(
      'an Error from the directory is a failed erase too, not an escape',
      () async {
        var started = 0;
        final result = await eraseAndStart(
          directory: () async => throw StateError('no support directory'),
          start: () async => started++,
        );
        expect(result, isA<ZenFailure<void>>());
        expect(
          (result as ZenFailure<void>).error.internalData?['code'],
          isNot(startAfterEraseFailedCode),
          reason: 'nothing was erased, and that is what is said',
        );
        expect(started, 0);
      },
    );

    test('a start that throws after the erase is its own failure', () async {
      final root = await Directory.systemTemp.createTemp('start_failed_erase');
      addTearDown(() => root.delete(recursive: true));
      final store = Directory('${root.path}/prudent_local')..createSync();
      File('${store.path}/store.db').writeAsStringSync('x');
      final result = await eraseAndStart(
        directory: () async => store,
        start: () async => throw StateError('the language store is unreadable'),
      );
      expect(result, isA<ZenFailure<void>>());
      final error = (result as ZenFailure<void>).error;
      expect(error, isA<ZenUnknownError>());
      expect(error.internalData?['code'], startAfterEraseFailedCode);
      expect(store.existsSync(), isFalse, reason: 'the erase did go through');
    });

    test('a preference that cannot be read does not keep the app from starting', () async {
      // Not the text the app wrote: reading it throws.
      SharedPreferences.setMockInitialValues({SharedPreferencesGettingStartedStore.key: 5});
      await expectLater(endPersistedGettingStarted(), throwsA(anything));

      var started = 0;
      final result = await eraseAndStart(
        directory: () async => _AbsentDirectory(),
        start: () async => started++,
      );
      expect(result, isA<ZenSuccess<void>>());
      expect(started, 1);
    });

    test('a successful erase removes the files, then starts once', () async {
      final root = await Directory.systemTemp.createTemp('start_failed_erase');
      addTearDown(() => root.delete(recursive: true));
      final store = Directory('${root.path}/prudent_local')..createSync();
      File('${store.path}/store.db').writeAsStringSync('x');
      var started = 0;
      var existedAtStart = true;
      final result = await eraseAndStart(
        directory: () async => store,
        start: () async {
          started++;
          existedAtStart = store.existsSync();
        },
      );
      expect(result, isA<ZenSuccess<void>>());
      expect(started, 1);
      expect(existedAtStart, isFalse);
    });
  });

  for (final locale in const ['en', 'uk', 'pl']) {
    testWidgets(
      '$locale: a failed erase is said and the page stays, not shown as done',
      (tester) async {
        tester.platformDispatcher.localesTestValue = [Locale(locale)];
        addTearDown(tester.platformDispatcher.clearLocalesTestValue);
        final l = lookupLocalLocalizations(Locale(locale));
        var started = 0;
        await tester.pumpWidget(
          StartFailedApp(
            error: const ZenUnknownError('the files do not decrypt'),
            onRetry: () {},
            // The real action over a directory that refuses to go: what main.dart wires.
            onErase: () => eraseAndStart(
              directory: () async => _UndeletableDirectory(),
              start: () async => started++,
            ),
            isLinux: false,
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text(l.startFailedErase));
        await tester.pumpAndSettle();
        await tester.tap(find.text(l.erase));
        await tester.pumpAndSettle();

        expect(find.text(l.startFailedEraseFailed), findsOneWidget);
        expect(find.byType(StartFailedPage), findsOneWidget);
        expect(started, 0);
        expect(tester.takeException(), isNull);
      },
    );
  }

  for (final locale in const ['en', 'uk', 'pl']) {
    testWidgets(
      '$locale: a start that throws after the erase says the copy was erased',
      (tester) async {
        tester.platformDispatcher.localesTestValue = [Locale(locale)];
        addTearDown(tester.platformDispatcher.clearLocalesTestValue);
        final l = lookupLocalLocalizations(Locale(locale));
        await tester.pumpWidget(
          StartFailedApp(
            error: const ZenUnknownError('the files do not decrypt'),
            onRetry: () {},
            onErase: () => eraseAndStart(
              // Nothing is left to delete: the erase goes through, then the start throws.
              directory: () async => _AbsentDirectory(),
              start: () async => throw StateError('cannot start'),
            ),
            isLinux: false,
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text(l.startFailedErase));
        await tester.pumpAndSettle();
        await tester.tap(find.text(l.erase));
        await tester.pumpAndSettle();

        expect(find.text(l.startFailedStartAfterEraseFailed), findsOneWidget);
        expect(find.text(l.startFailedEraseFailed), findsNothing);
        expect(find.byType(StartFailedPage), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('a second tap while the erase runs erases once', (tester) async {
    final l = lookupLocalLocalizations(const Locale('en'));
    final pending = Completer<ZenResult<void>>();
    var attempts = 0;
    await tester.pumpWidget(
      StartFailedApp(
        error: const ZenUnknownError('the files do not decrypt'),
        onRetry: () {},
        onErase: () {
          attempts++;
          return pending.future;
        },
        isLinux: false,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text(l.startFailedErase));
    await tester.pumpAndSettle();
    await tester.tap(find.text(l.erase));
    // The spinner animates for as long as the erase is pending: pump, never settle.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(attempts, 1);

    await tester.tap(find.text(l.startFailedErase), warnIfMissed: false);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text(l.erase), findsNothing, reason: 'no second question');
    expect(attempts, 1);

    pending.complete(ZenResult.err(const ZenUnknownError('refused')));
    await tester.pumpAndSettle();
    expect(find.text(l.startFailedEraseFailed), findsOneWidget);

    // Once it has answered, the button works again.
    await tester.tap(find.text(l.startFailedErase));
    await tester.pumpAndSettle();
    expect(find.text(l.erase), findsOneWidget);
  });

  testWidgets('two quick taps open one question', (tester) async {
    final l = lookupLocalLocalizations(const Locale('en'));
    await tester.pumpWidget(
      StartFailedApp(
        error: const ZenUnknownError('the files do not decrypt'),
        onRetry: () {},
        onErase: () async => ZenResult.ok(null),
        isLinux: false,
      ),
    );
    await tester.pumpAndSettle();

    // Both calls are the callback the button held when it was tapped, with no frame between them:
    // a tap in the test rebuilds the button first, which would let the disabled button do the
    // refusing, and a quick real tap lands before that rebuild.
    final onPressed = tester
        .widget<ZenButton>(find.widgetWithText(ZenButton, l.startFailedErase))
        .onPressed!;
    onPressed();
    onPressed();
    await tester.pumpAndSettle();
    expect(find.text(l.erase), findsOneWidget);

    await tester.tap(find.text(l.cancel));
    await tester.pumpAndSettle();
    expect(
      find.text(l.erase),
      findsNothing,
      reason: 'one question, one answer',
    );
  });

  testWidgets('a start that replaces the page leaves nothing behind', (
    tester,
  ) async {
    final l = lookupLocalLocalizations(const Locale('en'));
    final started = ValueNotifier(false);
    addTearDown(started.dispose);
    await tester.pumpWidget(
      ValueListenableBuilder<bool>(
        valueListenable: started,
        // What runApp does in the real app: the page is gone while the start is still answering.
        builder: (context, done, _) => done
            ? const SizedBox()
            : StartFailedApp(
                error: const ZenUnknownError('the files do not decrypt'),
                onRetry: () {},
                onErase: () => eraseAndStart(
                  directory: () async => _AbsentDirectory(),
                  start: () async {
                    started.value = true;
                    // Answers only after the frame that removed the page, as a real start does.
                    await WidgetsBinding.instance.endOfFrame;
                  },
                ),
                isLinux: false,
              ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text(l.startFailedErase));
    await tester.pumpAndSettle();
    await tester.tap(find.text(l.erase));
    await tester.pumpAndSettle();

    expect(find.byType(StartFailedPage), findsNothing);
    expect(find.text(l.startFailedEraseFailed), findsNothing);
    expect(find.text(l.startFailedStartAfterEraseFailed), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a declined question leaves the button usable', (tester) async {
    final l = lookupLocalLocalizations(const Locale('en'));
    var attempts = 0;
    await tester.pumpWidget(
      StartFailedApp(
        error: const ZenUnknownError('the files do not decrypt'),
        onRetry: () {},
        onErase: () async {
          attempts++;
          return ZenResult.ok(null);
        },
        isLinux: false,
      ),
    );
    await tester.pumpAndSettle();
    for (var i = 0; i < 2; i++) {
      await tester.tap(find.text(l.startFailedErase));
      await tester.pumpAndSettle();
      await tester.tap(find.text(l.cancel));
      await tester.pumpAndSettle();
    }
    expect(attempts, 0);
    await tester.tap(find.text(l.startFailedErase));
    await tester.pumpAndSettle();
    expect(find.text(l.erase), findsOneWidget);
  });

  testWidgets('a failed erase can be tried again', (tester) async {
    final l = lookupLocalLocalizations(const Locale('en'));
    var attempts = 0;
    await tester.pumpWidget(
      StartFailedApp(
        error: const ZenUnknownError('the files do not decrypt'),
        onRetry: () {},
        onErase: () async {
          attempts++;
          return ZenResult.err(const ZenUnknownError('refused'));
        },
        isLinux: false,
      ),
    );
    await tester.pumpAndSettle();
    for (var i = 1; i <= 2; i++) {
      await tester.tap(find.text(l.startFailedErase));
      await tester.pumpAndSettle();
      await tester.tap(find.text(l.erase));
      await tester.pumpAndSettle();
      expect(attempts, i);
    }
    expect(find.byType(StartFailedPage), findsOneWidget);
  });
}

/// A directory that exists and cannot be deleted: what `ZenStore.erase` turns into a failure.
final class _UndeletableDirectory implements Directory {
  @override
  Future<bool> exists() async => true;

  @override
  Future<FileSystemEntity> delete({bool recursive = false}) async =>
      throw const FileSystemException('Cannot delete', '/prudent_local');

  @override
  String get path => '/prudent_local';

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// A directory that is not there: `ZenStore.erase` of it succeeds without touching the disk, which
/// a widget test, on fake time, cannot wait for.
final class _AbsentDirectory implements Directory {
  @override
  Future<bool> exists() async => false;

  @override
  String get path => '/prudent_local';

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
