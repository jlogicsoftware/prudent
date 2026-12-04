// The erase offered on the start-failure page (ADR-100 T9, T10) is checked, not assumed: a failed
// erase is said to the person and the app is not started again over the files that are left
// (jlogicsoftware/prudent#321).
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prudent_local_client/app/erase_and_start.dart';
import 'package:prudent_local_client/app/start_failed_app.dart';
import 'package:prudent_local_client/app/start_failed_page.dart';
import 'package:prudent_local_client/l10n/generated/local_localizations.dart';
import 'package:zen_core/zen_core.dart';

void main() {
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
