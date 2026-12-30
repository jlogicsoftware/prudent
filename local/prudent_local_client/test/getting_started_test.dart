// The getting-started guide in Prudent Local (jlogicsoftware/prudent#78, ADR-196): over a real,
// empty store it comes after the security notice, writes nothing by itself, and offers the move of a
// server account for exactly as long as the store can still take one.
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prudent_local_client/app/erase_and_start.dart';
import 'package:prudent_local_client/core/local_session.dart';
import 'package:prudent_local_client/l10n/generated/local_localizations.dart';
import 'package:prudent_local_client/screens/erased_everywhere_screen.dart';
import 'package:prudent_local_client/screens/first_run_notice.dart';
import 'package:prudent_local_client/screens/move_in_screen.dart';
import 'package:prudent_local_store/prudent_local_store.dart' show MoveIn;
import 'package:prudent_ui/getting_started/getting_started_card.dart';
import 'package:prudent_ui/getting_started/getting_started_providers.dart';
import 'package:prudent_ui/getting_started/getting_started_stage.dart';
import 'package:prudent_ui/getting_started/getting_started_store.dart';
import 'package:prudent_ui/getting_started/shared_preferences_getting_started_store.dart';
import 'package:prudent_ui/l10n/generated/prudent_localizations.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zen_core/zen_core.dart';
import 'package:zen_ui_lock/zen_ui_lock.dart';

import 'support/ledger_setup.dart';
import 'support/local_app_harness.dart';
import 'support/test_picker_copies.dart';
import 'support/two_local_devices.dart';

/// Room for the account below the card: the page builds only what is near the screen, and the card's
/// rows are taller on Android.
const _tall = Size(1280, 2000);

void main() {
  final t = lookupPrudentLocalizations(const Locale('en'));
  final l = lookupLocalLocalizations(const Locale('en'));

  testWidgets('the security notice comes first, then the guide, and the store stays empty', (
    tester,
  ) async {
    final phone = (await twoDevices(tester)).phone;
    final harness = await LocalAppHarness.pump(tester, phone, firstRunSeen: false);
    expect(find.byType(FirstRunNotice), findsOneWidget);
    expect(find.byType(GettingStartedCard), findsNothing);

    await harness.tapText(l.firstRunNotNow);
    expect(find.byType(GettingStartedCard), findsOneWidget);
    expect(find.text(t.gettingStartedCheckFailed), findsNothing);
    expect(MoveIn(phone.prudent).possible, isTrue);

    await harness.tapText(l.moveInTitle);
    expect(find.byType(MoveInScreen), findsOneWidget);
  });

  testWidgets('the move is no longer offered once the store holds anything', (tester) async {
    final phone = (await twoDevices(tester)).phone;
    final harness = await LocalAppHarness.pump(tester, phone);
    expect(find.text(l.gettingStartedMoveInHint), findsOneWidget);

    // Categories only: still no account, so the guide itself stays.
    await harness.run(() => phone.ledger.startFresh());
    await harness.settle();
    expect(find.byType(GettingStartedCard), findsOneWidget);
    expect(find.text(l.gettingStartedMoveInHint), findsNothing);
  });

  testWidgets('accounts that arrive without being added here end the guide', (tester) async {
    final phone = (await twoDevices(tester)).phone;
    final harness = await LocalAppHarness.pump(tester, phone);
    expect(find.byType(GettingStartedCard), findsOneWidget);

    await harness.run(() => openBooks(phone.ledger));
    await harness.settleUntil(find.text('Wallet'));
    expect(find.byType(GettingStartedCard), findsNothing);
  });

  group('erasing this device\'s copy ends the guide: what syncs back was not added with it', () {
    for (final (stage, after) in [
      (GettingStartedStage.active, GettingStartedStage.unseen),
      (GettingStartedStage.hidden, GettingStartedStage.hidden),
    ]) {
      testWidgets('from ${stage.name} to ${after.name}', (tester) async {
        final devices = await twoDevices(tester);
        await tester.runAsync(() async {
          await openBooks(devices.laptop.ledger);
          await devices.sync();
        });
        final store = InMemoryGettingStartedStore(stage);
        final app = await LocalAppHarness.pump(
          tester,
          devices.phone,
          size: _tall,
          overrides: [gettingStartedStoreProvider.overrideWithValue(store)],
        );
        await app.settleUntil(find.text('Wallet'));
        expect(
          find.byType(GettingStartedCard),
          stage == GettingStartedStage.active ? findsOneWidget : findsNothing,
        );

        await app.run(devices.phone.eraseThisDevice);
        expect(store.read(), after);
        await app.run(devices.sync);
        await app.settleUntil(find.text('Wallet'));
        expect(find.byType(GettingStartedCard), findsNothing);
      });
    }

    testWidgets('while the PIN lock is up, as "Forgot PIN?" does', (tester) async {
      final phone = (await twoDevices(tester)).phone;
      final secrets = ZenMemoryLockStorage();
      await tester.runAsync(() async {
        final lock = (await ZenPinLock.load(storage: secrets, iterations: 1)).dataOrNull!;
        expect(await lock.enable('4826'), isA<ZenSuccess<void>>());
      });
      final store = InMemoryGettingStartedStore(GettingStartedStage.active);
      final app = await LocalAppHarness.pump(
        tester,
        phone,
        storage: secrets,
        overrides: [gettingStartedStoreProvider.overrideWithValue(store)],
      );
      expect(app.lock.isLocked, isTrue);

      await app.run(phone.eraseThisDevice);
      expect(app.lock.isLocked, isTrue);
      expect(store.read(), GettingStartedStage.unseen);
    });

    testWidgets('starting again after an erasure everywhere', (tester) async {
      final devices = await twoDevices(tester, TransportKind.sharedFolder);
      final store = InMemoryGettingStartedStore(GettingStartedStage.active);
      final app = await LocalAppHarness.pump(
        tester,
        devices.phone,
        overrides: [gettingStartedStoreProvider.overrideWithValue(store)],
      );
      await app.run(devices.phone.eraseEverywhere);
      await app.settleUntil(find.byType(ErasedEverywhereScreen));
      await app.run(devices.phone.startAfresh);
      expect(store.read(), GettingStartedStage.unseen);
      // The store is empty again.
      await app.settleUntil(find.byType(GettingStartedCard));
    });

    testWidgets('but not an erasure that failed: the data is still there', (tester) async {
      final root = Directory.systemTemp.createTempSync('getting_started_stuck');
      final data = Directory('${root.path}/data')..createSync();
      final session = (await tester.runAsync(
        () => LocalSession.open(
          directory: _StuckDirectory(Directory('${data.path}/prudent_local')),
          dataDirectory: data,
          deviceName: 'Phone',
          storeKey: List.filled(32, 7),
          secrets: ZenMemoryLockStorage(),
          start: (store, {required folder, required syncKey}) async =>
              const ZenResult.err(ZenValidationError('no transport in this test')),
          pickerCopies: testPickerCopies(root),
        ),
      ))!.dataOrNull!;
      addTearDown(
        () => tester.runAsync(() async {
          await session.shutDown();
          await root.delete(recursive: true);
        }),
      );
      await tester.runAsync(() => openBooks(session.ledger));
      final store = InMemoryGettingStartedStore(GettingStartedStage.active);
      final app = await LocalAppHarness.pump(
        tester,
        session,
        size: _tall,
        overrides: [gettingStartedStoreProvider.overrideWithValue(store)],
      );
      final before = session.generation;

      expect(await app.run(session.eraseThisDevice), isA<ZenFailure<LocalErasure>>());
      expect(session.generation, greaterThan(before), reason: 'the old files were opened again');
      await app.settleUntil(find.text('Wallet'));
      expect(store.read(), GettingStartedStage.active);
      await app.settleUntil(find.byType(GettingStartedCard));
    });

    test('erasing a copy that could not be opened, before the app starts again', () async {
      SharedPreferences.setMockInitialValues({
        SharedPreferencesGettingStartedStore.key: GettingStartedStage.active.name,
      });
      final root = await Directory.systemTemp.createTemp('getting_started_erase');
      addTearDown(() => root.delete(recursive: true));
      final copy = Directory('${root.path}/prudent_local')..createSync();
      late GettingStartedStage atStart;
      final result = await eraseAndStart(
        directory: () async => copy,
        start: () async => atStart = SharedPreferencesGettingStartedStore(
          await SharedPreferences.getInstance(),
        ).read(),
      );
      expect(result, isA<ZenSuccess<void>>());
      expect(atStart, GettingStartedStage.unseen);
    });
  });
}

/// A real directory that refuses to be deleted.
final class _StuckDirectory implements Directory {
  const _StuckDirectory(this._real);

  final Directory _real;

  @override
  String get path => _real.path;

  @override
  Future<bool> exists() => _real.exists();

  @override
  bool existsSync() => _real.existsSync();

  @override
  Future<Directory> create({bool recursive = false}) => _real.create(recursive: recursive);

  @override
  void createSync({bool recursive = false}) => _real.createSync(recursive: recursive);

  @override
  Stream<FileSystemEntity> list({bool recursive = false, bool followLinks = true}) =>
      _real.list(recursive: recursive, followLinks: followLinks);

  @override
  Future<FileSystemEntity> delete({bool recursive = false}) async =>
      throw FileSystemException('Cannot delete', path);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
