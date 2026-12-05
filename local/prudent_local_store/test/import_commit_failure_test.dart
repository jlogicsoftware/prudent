// Unit 8b (ADR-114): the server's ImportCommitFailureTest on Local — everything that can go wrong
// between a preview and its commit — plus what only Local has: a crash inside the one batch that
// writes the records and the completed session, and a change that lands between the commit's checks
// and its write (a sync already queued), which the batch's preconditions refuse (jZenDev/jZen#251).
//
// Every refusal must name a rule and rows and quote nothing, write nothing, and leave the review
// there to be fixed; every crash must end, after the next launch, with each row in the ledger once —
// including a duplicate the person chose to include, whose occurrence is chosen at commit time.
import 'package:fixnum/fixnum.dart';
import 'package:prudent_local_core/prudent_local_core.dart';
import 'package:prudent_local_store/prudent_local_store.dart';
import 'package:prudent_proto/generated/prudent/v1/accounts.pb.dart' as wire;
import 'package:prudent_proto/generated/prudent/v1/categories.pb.dart' as wire;
import 'package:prudent_proto/generated/prudent/v1/imports.pb.dart' as wire;
import 'package:test/test.dart';
import 'package:zen_core/zen_core.dart';

import 'support/imports.dart';

void main() {
  late ImportWorld w;
  late String erste;
  late String spending;
  late String income;
  late String other;

  setUp(() async {
    w = await ImportWorld.create();
    erste = await w.account();
    spending = await w.category('Spending', kind: wire.CategoryKind.CATEGORY_KIND_EXPENSE);
    income = await w.category('Income', kind: wire.CategoryKind.CATEGORY_KIND_INCOME);
    other = await w.category('Other');
  });
  tearDown(() => w.dispose());

  Future<wire.ImportSession> previewed() =>
      w.previewed(Erste.base(), account: erste, expense: spending, income: income);

  /// A 409 with exactly [message], naming no category or account by its name.
  void assertRule(ZenError refused, String message) {
    expect(refused.message, message);
    expect(refused.internalData?['code'], 'conflict');
    for (final name in ['Spending', 'Income', 'Other', 'Erste']) {
      expect(refused.message.contains(name), isFalse);
    }
  }

  Future<void> assertStillOpenAndEmpty(String id) async {
    expect(w.records(), isEmpty);
    final read = ok(await w.imports.get(id));
    expect(read.state, wire.ImportSessionState.IMPORT_SESSION_STATE_PREVIEWED);
    expect(read.rows, hasLength(5), reason: 'the review is still there to be fixed');
  }

  Future<void> editCategory(String id, {wire.CategoryKind? kind}) async {
    final c = ok(await w.ledger.getCategory(id));
    ok(
      await w.ledger.updateCategory(
        id,
        wire.UpdateCategoryRequest(title: c.title, iconKey: c.iconKey, kind: kind ?? c.kind),
      ),
    );
  }

  Future<void> editAccount({bool active = true, List<String> currencies = const ['PLN']}) async {
    ok(
      await w.ledger.updateAccount(
        erste,
        wire.UpdateAccountRequest(
          name: 'Erste',
          type: wire.AccountType.ACCOUNT_TYPE_CHECKING,
          isActive: active,
          accountNumber: Erste.account,
          balances: [
            for (final c in currencies) wire.CurrencyBalance(currency: c, amountMinor: Int64.ZERO),
          ],
        ),
      ),
    );
  }

  group('the world changes after the preview', () {
    test(
      'a category removed after it was chosen is named by rule and rows; nothing is written',
      () async {
        final s = await previewed();
        ok(await w.ledger.deleteCategory(spending));
        assertRule(
          refused(await w.commit(s.id, 5), 409),
          'The statement was rejected at rows 1, 2, 4, 5 (commit.category_unavailable).',
        );
        await assertStillOpenAndEmpty(s.id);
        ok(await w.defaults(s.id, expense: other));
        expect(ok(await w.commit(s.id, 5)).committedWritten, 5);
        expect(await w.net(erste), Erste.baseNet);
      },
    );

    test('a category archived after it was chosen for one row is named by that row', () async {
      final s = await previewed();
      ok(await w.row(s.id, 2, category: other));
      ok(await w.ledger.archiveCategory(other));
      assertRule(
        refused(await w.commit(s.id, 5), 409),
        'The statement was rejected at row 2 (commit.category_unavailable).',
      );
      await assertStillOpenAndEmpty(s.id);
      ok(await w.ledger.restoreCategory(other));
      expect(ok(await w.commit(s.id, 5)).committedWritten, 5);
    });

    test('a category that now files only the other direction is refused for those rows', () async {
      final s = await previewed();
      await editCategory(income, kind: wire.CategoryKind.CATEGORY_KIND_EXPENSE);
      assertRule(
        refused(await w.commit(s.id, 5), 409),
        'The statement was rejected at row 3 (commit.category_unavailable).',
      );
      await assertStillOpenAndEmpty(s.id);
    });

    test(
      'a statement whose every row lost its category names ten rows and counts the rest',
      () async {
        final s = await w.previewed(
          ErsteStatements.manyCards(13),
          account: erste,
          expense: spending,
          income: income,
        );
        ok(await w.ledger.deleteCategory(spending));
        assertRule(
          refused(await w.commit(s.id, 13), 409),
          'The statement was rejected at rows 1, 2, 3, 4, 5, 6, 7, 8, 9, 10 and 3 more '
          '(commit.category_unavailable).',
        );
        expect(w.records(), isEmpty);
      },
    );

    test(
      'an account renumbered after the preview is refused; the old number restores it',
      () async {
        final s = await previewed();
        await w.renumber(erste, Erste.otherAccount);
        assertRule(
          refused(await w.commit(s.id, 5), 409),
          'The statement was rejected (account.identity_mismatch).',
        );
        await assertStillOpenAndEmpty(s.id);
        await w.renumber(erste, null);
        assertRule(
          refused(await w.commit(s.id, 5), 409),
          'The statement was rejected (account.number_missing).',
        );
        expect(w.records(), isEmpty);
        await w.renumber(erste, Erste.account);
        expect(ok(await w.commit(s.id, 5)).committedWritten, 5);
      },
    );

    test('an account that stopped being usable is named by rule; nothing is written', () async {
      final s = await previewed();
      const unavailable = 'The statement was rejected (commit.account_unavailable).';
      await editAccount(active: false);
      assertRule(refused(await w.commit(s.id, 5), 409), unavailable);
      await assertStillOpenAndEmpty(s.id);
      await editAccount(currencies: ['EUR']);
      assertRule(refused(await w.commit(s.id, 5), 409), unavailable);
      expect(w.records(), isEmpty);
      await editAccount();
      expect(ok(await w.commit(s.id, 5)).committedWritten, 5);
      expect(await w.net(erste), Erste.baseNet);
    });

    test('a destination deleted together with its records cannot receive the commit', () async {
      final s = await previewed();
      ok(await w.ledger.deleteAccount(erste, deleteRecords: true));
      assertRule(
        refused(await w.commit(s.id, 5), 409),
        'The statement was rejected (commit.account_unavailable).',
      );
      expect(w.records(), isEmpty);
      expect(
        ok(await w.imports.get(s.id)).state,
        wire.ImportSessionState.IMPORT_SESSION_STATE_PREVIEWED,
      );
      expect(
        ok(await w.imports.discard(s.id)).state,
        wire.ImportSessionState.IMPORT_SESSION_STATE_DISCARDED,
      );
    });
  });

  group('the session ends under the person', () {
    test('a session that expired mid-flow cannot be committed and is ended by seeing it', () async {
      final s = await previewed();
      w.nowMs += const Duration(hours: 24).inMilliseconds;
      expect(refused(await w.commit(s.id, 5), 409).message, contains('expired'));
      expect(w.records(), isEmpty);
      final read = ok(await w.imports.get(s.id));
      expect(read.state, wire.ImportSessionState.IMPORT_SESSION_STATE_EXPIRED);
      expect(read.rows, isEmpty);
      final again = await previewed();
      expect(ok(await w.commit(again.id, 5)).committedWritten, 5);
    });

    test('two commits of one session at once: the same answer, written once', () async {
      final s = await previewed();
      final both = await Future.wait([w.commit(s.id, 5), w.commit(s.id, 5)]);
      expect(ok(both[0]), ok(both[1]));
      expect(w.records(), hasLength(5));
      expect(refused(await w.commit(s.id, 4), 409).message, contains('different number'));
      refused(await w.preview(s.id), 409);
      expect(w.records(), hasLength(5));
    });

    test('a discard and a commit of one session, in either order, write at most once', () async {
      final discardedFirst = await previewed();
      ok(await w.imports.discard(discardedFirst.id));
      refused(await w.commit(discardedFirst.id, 5), 409);
      expect(w.records(), isEmpty);
      final committedFirst = await previewed();
      ok(await w.commit(committedFirst.id, 5));
      refused(await w.imports.discard(committedFirst.id), 409);
      expect(
        ok(await w.imports.get(committedFirst.id)).state,
        wire.ImportSessionState.IMPORT_SESSION_STATE_COMMITTED,
      );
      expect(w.records(), hasLength(5));
    });
  });

  group('a phase fails', () {
    test(
      'a row the ledger refuses, at any row, is named by rule and row and writes nothing',
      () async {
        for (var at = 1; at <= 5; at++) {
          final s = await previewed();
          final faulty = w.workflow(
            faults: ImportFaults(
              beforeRow: (row) {
                if (row == at) throw const Refusal.invalid('5.15', "Refused 'SKLEP A TESTOWY'");
              },
            ),
          );
          final error = refused(
            await faulty.commit(s.id, wire.CommitImportSessionRequest(confirmedAcceptedRows: 5)),
            409,
          );
          assertRule(error, 'The statement was rejected at row $at (commit.row_refused).');
          expect(error.message.contains('SKLEP'), isFalse);
          await assertStillOpenAndEmpty(s.id);
          expect(ok(await w.commit(s.id, 5)).committedWritten, 5, reason: 'retry after row $at');
          expect(w.records(), hasLength(5));
          expect(await w.net(erste), Erste.baseNet);
          for (final r in w.records().keys) {
            ok(await w.ledger.deleteRecord(r));
          }
        }
      },
    );

    // Why the crash point is not a fixed number of files (jlogicsoftware/prudent#282): the batch
    // replaces `meta.zen` and then one file per *shard* its keys fall in (jZen's `ZenStore._persist`:
    // 64 shards, an FNV-1a hash of the key). The commit's batch is one record and the completed session,
    // and their ids differ on every run — the account id is minted at random, and the occurrence of
    // the included duplicate differs per round — so the two keys share a shard about one time in 64.
    // That batch replaces 2 files, not 3, and a hook that throws "once more than 2 files were replaced"
    // never fires: the commit succeeds, the test proves nothing for that round, and it failed once in
    // seven full runs. So each round learns the batch's file count from the hook's own `total`, crashes
    // at a point that exists in it, and fails if the hook did not fire or the batch was not the one
    // journaled `writeAll` the test claims.
    test('a crash inside the batch leaves the records and the completed session together, and '
        'an included duplicate is written once', () async {
      ok(await w.commit((await previewed()).id, 5));
      for (var round = 0; round < 3; round++) {
        final s = await previewed();
        ok(await w.row(s.id, 1, include: true));
        final before = w.records().length;
        // jZen's test hook: the batch stops after the `round + 1`-th file is replaced (the last one,
        // when the batch has fewer), as power loss would. Reopening finishes the journaled batch.
        final calls = <(int, int)>[];
        int crashAt(int total) => round + 1 < total ? round + 1 : total;
        await w.reopen(
          afterFileReplaced: (replaced, total) async {
            calls.add((replaced, total));
            if (replaced == crashAt(total)) {
              throw StateError('power lost after $replaced of $total');
            }
          },
        );
        final crashed = await w.commit(s.id, 1).then<Object?>((r) => r, onError: (Object e) => e);
        expect(
          crashed,
          isNot(isA<ZenSuccess<Object?>>()),
          reason: 'the crash hook must fire in every round; calls: $calls',
        );
        // The commit went through exactly one journaled batch: one run of calls over one total, the
        // last of which crashed. A write that bypassed the batch would leave `calls` empty.
        expect(calls, isNotEmpty, reason: 'the commit never reached a journaled writeAll');
        final total = calls.first.$2;
        expect(
          total,
          inInclusiveRange(2, 3),
          reason: 'meta.zen plus the shard of the record and of the session — one or two',
        );
        expect(calls.map((c) => c.$1).toList(), [for (var i = 1; i <= calls.length; i++) i]);
        expect(calls.every((c) => c.$2 == total), isTrue);
        expect(calls.last.$1, crashAt(total));
        await w.reopen();
        final read = ok(await w.imports.get(s.id));
        expect(read.state, wire.ImportSessionState.IMPORT_SESSION_STATE_COMMITTED);
        expect((read.committedWritten, read.committedAlreadyImported), (1, 0));
        expect(w.records(), hasLength(before + 1), reason: 'the batch landed whole, once');
        // A retry answers the stored counts and writes nothing more.
        expect(ok(await w.commit(s.id, 1)).committedWritten, 1);
        expect(w.records(), hasLength(before + 1));
      }
      final row1 = w.records().values.where((r) => r.posting.amountMinor == Int64(-710));
      expect(row1.map((r) => r.importKey.occurrence).toList()..sort(), [1, 2, 3, 4]);
    });
  });

  group('a change lands between the commit\'s checks and its write (jZenDev/jZen#251)', () {
    /// Commits [id] with [change] made after the plan and before the batch, as a sync already
    /// queued would land; answers the refusal.
    Future<ZenError> commitAcross(String id, Future<void> Function() change, int status) async {
      final racing = w.workflow(faults: ImportFaults(beforeWrite: change));
      return refused(
        await racing.commit(id, wire.CommitImportSessionRequest(confirmedAcceptedRows: 5)),
        status,
      );
    }

    test(
      'a category archived meanwhile refuses the batch by rule and rows; nothing is written',
      () async {
        final s = await previewed();
        final error = await commitAcross(s.id, () async {
          ok(await w.ledger.archiveCategory(spending));
        }, 409);
        assertRule(
          error,
          'The statement was rejected at rows 1, 2, 4, 5 (commit.category_unavailable).',
        );
        await assertStillOpenAndEmpty(s.id);
      },
    );

    test('a destination deleted meanwhile refuses the batch; nothing is written', () async {
      final s = await previewed();
      final error = await commitAcross(s.id, () async {
        ok(await w.ledger.deleteAccount(erste));
      }, 409);
      assertRule(error, 'The statement was rejected (commit.account_unavailable).');
      expect(w.records(), isEmpty);
    });

    test('a row\'s record arriving meanwhile with another category refuses the batch instead of '
        'writing over it, and the retry counts it as imported', () async {
      final s = await previewed();
      final error = await commitAcross(s.id, () async {
        // As another device's commit of the same statement, synced in: the same id, its category.
        final row1 = ok(w.store.importSessions.get(s.id)).rows.first;
        ok(
          await w.store.putRecord(
            Record(
              id: DerivedIds.imported(erste, row1.fingerprint, row1.occurrence),
              title: 'theirs',
              posting: Posting(accountId: erste, currency: 'PLN', amountMinor: Int64(-710)),
              date: '2026-03-10',
              categoryId: other,
              importKey: ImportKey(fingerprint: row1.fingerprint, occurrence: row1.occurrence),
            ),
          ),
        );
      }, 409);
      expect(error.message, contains('changed'));
      expect(w.records(), hasLength(1), reason: 'only the record that arrived');
      expect(w.records().values.single.categoryId, other, reason: 'not written over');
      final again = ok(await w.preview(s.id));
      expect((again.acceptedRows, again.duplicateRows), (4, 1));
      expect(ok(await w.commit(s.id, 4)).committedWritten, 4);
      expect(await w.net(erste), Erste.baseNet);
    });

    test('a session discarded meanwhile refuses the batch; nothing is written', () async {
      final s = await previewed();
      await commitAcross(s.id, () async {
        // Another workflow on the same store, as a second screen of the app would be.
        ok(await w.workflow().discard(s.id));
      }, 409);
      expect(w.records(), isEmpty);
      expect(
        ok(await w.imports.get(s.id)).state,
        wire.ImportSessionState.IMPORT_SESSION_STATE_DISCARDED,
      );
    });
  });
}
