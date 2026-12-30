// Two devices that each moved in an export of one server account, where the server deleted something
// between the two (ADR-198), on the real screens: the issue names what is meant, removing asks first
// and names it again, keeping does not ask, and a keep that meets a removal is a conflict in words.
// The rules themselves are the store package's `moved_rows_gone_test.dart`. Synthetic data only.
import 'package:fixnum/fixnum.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prudent_local_client/l10n/generated/local_localizations.dart';
import 'package:prudent_local_client/l10n/pl_store_localizations.dart';
import 'package:prudent_local_store/prudent_local_store.dart';
import 'package:prudent_proto/generated/prudent/v1/accounts.pb.dart' as wire;
import 'package:prudent_proto/generated/prudent/v1/budgets.pb.dart' as wire;
import 'package:prudent_proto/generated/prudent/v1/categories.pb.dart' as wire;
import 'package:prudent_proto/generated/prudent/v1/privacy.pb.dart' as wire;
import 'package:prudent_proto/generated/prudent/v1/records.pb.dart' as wire;
import 'package:prudent_proto/generated/prudent/v1/settings.pb.dart' as wire;
import 'package:prudent_ui/l10n/generated/prudent_localizations.dart';
import 'package:zen_ui_store/zen_ui_store.dart';
import 'package:zen_ui_widgets/zen_ui_widgets.dart';

import 'support/ledger_setup.dart';
import 'support/local_app_harness.dart';
import 'support/two_local_devices.dart';

String _id(int n) => '00000000-0000-4000-8000-${'$n'.padLeft(12, '0')}';
final _wallet = _id(1);
final _old = _id(2);
final _food = _id(3);

const _olderMs = 1794830400000;
const _newerMs = _olderMs + 86400000;

wire.Account _account(String id, String name, int minor) => wire.Account(
  id: id,
  name: name,
  type: wire.AccountType.ACCOUNT_TYPE_CASH,
  isActive: true,
  includeInTotal: true,
  includeInOverview: true,
  balances: [wire.CurrencyBalance(currency: 'PLN', amountMinor: Int64(minor))],
);

wire.Record _bread(int n, String account) => wire.Record(
  id: _id(10 + n),
  title: 'Bread $n',
  amountMinor: Int64(-100),
  currency: 'PLN',
  date: '2026-11-0$n',
  accountId: account,
  categoryId: _food,
);

wire.DataExport _export(
  int atMs, {
  required List<wire.Account> accounts,
  List<wire.Record> records = const [],
  List<wire.Budget> budgets = const [],
  List<wire.ExportImportKey> keys = const [],
}) => wire.DataExport(
  formatVersion: 1,
  exportedAtMs: Int64(atMs),
  profile: wire.ExportProfile(
    email: 'someone@example.com',
    createdAtMs: Int64(1780000000000),
  ),
  settings: wire.Settings(mainCurrency: 'PLN'),
  accounts: accounts,
  categories: [wire.Category(id: _food, title: 'Food', iconKey: 'food')],
  records: records,
  budgets: budgets,
  recordImportKeys: keys,
);

/// The older export has an account "Old" with four records, and a budget; the newer has neither.
Future<void> _deletedOnTheServer(TwoLocalDevices devices) => _meet(
  devices,
  _export(
    _olderMs,
    accounts: [_account(_wallet, 'Wallet', 10000), _account(_old, 'Old', 4600)],
    records: [for (var n = 1; n <= 4; n++) _bread(n, _old)],
    budgets: [
      wire.Budget(
        categoryId: _food,
        month: '2026-11',
        currency: 'PLN',
        amountMinor: Int64(40000),
      ),
    ],
  ),
  _export(_newerMs, accounts: [_account(_wallet, 'Wallet', 10000)]),
);

/// One imported record, moved from "Wallet" to "Old" on the server between the exports.
Future<void> _movedOnTheServer(TwoLocalDevices devices) => _meet(
  devices,
  _export(
    _olderMs,
    accounts: [_account(_wallet, 'Wallet', 9900), _account(_old, 'Old', 5000)],
    records: [_bread(1, _wallet)],
    keys: [
      wire.ExportImportKey(
        recordId: _id(11),
        fingerprint: 'v1:${'a' * 64}',
        occurrence: 1,
      ),
    ],
  ),
  _export(
    _newerMs,
    accounts: [_account(_wallet, 'Wallet', 10000), _account(_old, 'Old', 4900)],
    records: [_bread(1, _old)],
  ),
);

Future<void> _meet(
  TwoLocalDevices devices,
  wire.DataExport older,
  wire.DataExport newer,
) async {
  for (final (session, export) in [
    (devices.laptop, older),
    (devices.phone, newer),
  ]) {
    expect(await MoveIn(session.prudent).run(export), isA<MovedIn>());
  }
  await devices.sync();
}

void main() {
  final t = lookupPrudentLocalizations(const Locale('en'));
  final l = lookupLocalLocalizations(const Locale('en'));
  final s = lookupStoreLocalizations(const Locale('en'));

  Future<(LocalAppHarness, TwoLocalDevices)> openIssues(
    WidgetTester tester,
    Future<void> Function(TwoLocalDevices devices) arrange,
  ) async {
    final devices = await twoDevices(tester);
    await tester.runAsync(() => arrange(devices));
    final app = await LocalAppHarness.pump(tester, devices.phone);
    await app.openTab(t.navSettings);
    await app.tapText(l.settingsConflicts);
    return (app, devices);
  }

  /// Presses a button that asks before it writes, on the real event loop, because what is written
  /// after the dialog closes runs where the press started.
  Future<void> press(LocalAppHarness app, String action) =>
      app.tapReal(find.text(action), wait: const Duration(milliseconds: 100));

  /// The first five of the seven items: accounts come first, then records; the budget and the
  /// currency of "Old" are behind the "…".
  const names =
      'Old; Bread 1, 2026-11-01; Bread 2, 2026-11-02; '
      'Bread 3, 2026-11-03; Bread 4, 2026-11-04; …';

  testWidgets('names the items; delete asks first and names them again', (
    tester,
  ) async {
    final (app, devices) = await openIssues(tester, _deletedOnTheServer);
    final store = devices.phone.prudent;
    await app.tapText(l.issueMovedRowsGone);
    // No full stop after the "…" that ends a cut list.
    String cut(String text) => text.replaceFirst('….', '…');
    final body = cut(l.issueMovedRowsGoneBody('7', names));
    expect(body, contains('2026-11-04; … If you deleted them'));
    expect(find.text(body), findsOneWidget);

    await press(app, l.actionRemoveMovedRows);
    expect(find.text(l.confirmRemoveMovedRowsTitle), findsOneWidget);
    expect(find.text(cut(l.confirmRemoveMovedRowsBody(names))), findsOneWidget);
    await app.tapText(s.cancelButton);
    expect(store.accounts.list().dataOrNull, hasLength(2));

    await press(app, l.actionRemoveMovedRows);
    await app.tapReal(find.widgetWithText(ZenButton, l.confirmDeleteButton));
    expect(store.accounts.list().dataOrNull!.single.name, 'Wallet');
    expect(store.records.list().dataOrNull, isEmpty);
    expect(store.budgets.list().dataOrNull, isEmpty);
    expect(find.text(l.issueMovedRowsGone), findsNothing);
  });

  testWidgets('a refusal says that everything is still in use', (tester) async {
    final (app, devices) = await openIssues(tester, (devices) async {
      await _deletedOnTheServer(devices);
      final store = devices.phone.prudent;
      ok(await store.deleteBudget(store.budgets.list().dataOrNull!.single.id));
      ok(
        await store.putRecord(
          store.records.list().dataOrNull!.first.deepCopy()
            ..id = store.newId()
            ..clearKeptAsOfMs(),
        ),
      );
    });
    await app.tapText(l.issueMovedRowsGone);
    await press(app, l.actionRemoveMovedRows);
    await app.tapReal(find.widgetWithText(ZenButton, l.confirmDeleteButton));
    expect(find.text(s.issueFailed(l.repairStillUsed)), findsOneWidget);
    expect(devices.phone.prudent.accounts.list().dataOrNull, hasLength(2));
  });

  testWidgets('a second copy has one button, which asks about the copies', (
    tester,
  ) async {
    final (app, devices) = await openIssues(tester, _movedOnTheServer);
    await app.tapText(l.issueMovedRowsTwice);
    const name = 'Bread 1, 2026-11-01';
    expect(find.text(l.issueMovedRowsTwiceBody('1', name)), findsOneWidget);
    expect(find.text(l.actionKeepMovedRows), findsNothing);
    await press(app, l.actionRemoveMovedCopies);
    expect(find.text(l.confirmRemoveMovedCopiesBody(name)), findsOneWidget);
    await app.tapReal(find.widgetWithText(ZenButton, l.confirmDeleteButton));
    expect(devices.phone.prudent.records.list().dataOrNull, hasLength(1));
    expect(find.text(l.issueMovedRowsTwice), findsNothing);
  });

  for (final tag in ['en', 'uk', 'pl']) {
    testWidgets('a second copy with another amount shows both in $tag', (
      tester,
    ) async {
      final locale = Locale(tag);
      final l = lookupLocalLocalizations(locale);
      final s = tag == 'pl'
          ? PlStoreLocalizations()
          : lookupStoreLocalizations(locale);
      final devices = await twoDevices(tester);
      await tester.runAsync(() async {
        await _movedOnTheServer(devices);
        final store = devices.phone.prudent;
        final copy = store.records.list().dataOrNull!.singleWhere(
          (r) => r.hasImportKey(),
        );
        ok(
          await store.putRecord(
            copy.deepCopy()..posting.amountMinor = Int64(-1100),
          ),
        );
      });
      final app = await LocalAppHarness.pump(
        tester,
        devices.phone,
        locale: locale,
      );
      await app.tapText(s.reviewButton);
      await app.tapText(l.issueMovedRowsTwice);
      final name = l.movedCopyAmounts(
        'Bread 1, 2026-11-01',
        '-11.00 PLN',
        '-1.00 PLN',
      );
      final note = '\n\n${l.movedCopyAmountsNote}';
      expect(
        find.text('${l.issueMovedRowsTwiceBody('1', name)}$note'),
        findsOneWidget,
      );
      await press(app, l.actionRemoveMovedCopies);
      expect(
        find.text('${l.confirmRemoveMovedCopiesBody(name)}$note'),
        findsOneWidget,
      );
    });

    testWidgets(
      'kept here and deleted elsewhere is a conflict in $tag that says '
      'which export the item was checked against',
      (tester) async {
        final locale = Locale(tag);
        final l = lookupLocalLocalizations(locale);
        final s = tag == 'pl'
            ? PlStoreLocalizations()
            : lookupStoreLocalizations(locale);
        final devices = await twoDevices(tester);
        await tester.runAsync(() => _deletedOnTheServer(devices));
        final app = await LocalAppHarness.pump(
          tester,
          devices.phone,
          locale: locale,
        );
        await app.tapText(s.reviewButton);
        await app.tapText(l.issueMovedRowsGone);
        await app.tapReal(find.text(l.actionKeepMovedRows));
        expect(find.text(l.confirmRemoveMovedRowsTitle), findsNothing);
        await app.run(() async {
          final issue = ok(IntegrityRunner(devices.laptop.prudent).evaluate())
              .singleWhere((i) => i.code == 'move_in.rows_gone');
          ok(
            await issue.actions
                .singleWhere((a) => a.code == 'remove_moved_rows')
                .run(),
          );
          await devices.sync();
        });
        await app.settle();
        await app.tapText(l.conflictAccount('Old'));
        expect(find.text(l.fieldKeptAsOf), findsOneWidget);
        final day = DateTime.fromMillisecondsSinceEpoch(_newerMs);
        expect(
          find.text(day.toIso8601String().substring(0, 10)),
          findsOneWidget,
        );
        expect(find.text('keptAsOfMs'), findsNothing);
      },
    );
  }
}
