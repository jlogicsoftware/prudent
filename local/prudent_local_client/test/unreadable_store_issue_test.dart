// The one issue of a store that cannot be read (`store.unreadable`, jlogicsoftware/prudent#278, the
// nit of #269): its only action, "Try again", writes nothing and returns success without reading
// anything. This pins why that is enough. `ZenIssueSource.issues` is called again by the banner and the
// list after the action closes, and it asks the runner, which reads the store afresh every time; so
// the issue goes the moment the store can be read again, and stays for as long as it cannot.
//
// The unreadable record is delivered the way any record from outside arrives, `ZenStore.receive`: a
// version of an account whose name field is cut off in the middle of its bytes (a damaged or newer
// record), and then a later version of the same record that reads.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prudent_local_client/integrity/prudent_issue_source.dart';
import 'package:prudent_local_client/l10n/generated/local_localizations.dart';
import 'package:prudent_local_store/prudent_local_store.dart';
import 'package:zen_store/zen_store.dart';
import 'package:zen_ui_store/zen_ui_store.dart';

void main() {
  late Directory root;
  late ZenStore donor;
  late ZenStore subject;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('prudent_local_unreadable');
    Future<ZenStore> open(String name, int key) async => (await ZenStore.open(
      Directory('${root.path}/$name'),
      deviceName: name,
      key: List.filled(32, key),
    )).dataOrNull!;
    donor = await open('donor', 1);
    subject = await open('subject', 2);
  });

  tearDown(() async {
    await donor.close();
    await subject.close();
    await root.delete(recursive: true);
  });

  /// The donor's record [name] as a payload, edited by [change] on its decoded JSON.
  ZenIncomingRecord payload(
    String name,
    void Function(Map<String, Object?> version) change,
  ) {
    final json =
        jsonDecode(utf8.decode(donor.outgoing(name)!.payload))
            as Map<String, Object?>;
    final fields =
        (json['record']! as Map<String, Object?>)['f']! as Map<String, Object?>;
    for (final versions in fields.values) {
      change((versions! as List<Object?>).single! as Map<String, Object?>);
    }
    return ZenIncomingRecord(
      name,
      Uint8List.fromList(utf8.encode(jsonEncode(json))),
      null,
    );
  }

  test(
    'Try again re-reads: the issue stays while the store is unreadable and is gone when it reads',
    () async {
      final t = lookupLocalLocalizations(const Locale('en'));
      final id = donor.newId();
      final written = await PrudentLocalStore(donor).putAccount(
        Account(
          id: id,
          name: 'Wallet',
          kind: AccountKind.ACCOUNT_KIND_CASH,
          active: true,
          includeInTotal: true,
          includeInOverview: true,
        ),
      );
      expect(written.isSuccess, isTrue, reason: '${written.errorOrNull}');
      final name = 'accounts:$id';
      final prudent = PrudentLocalStore(subject);
      final source = prudentIssueSource(IntegrityRunner(prudent), t);

      // 1. Version 1 of the record, its `name` field (key 0x12, length 127) cut after one byte.
      final damaged = payload(name, (version) {
        if (version['p'] is String) {
          final bytes = base64Decode(version['p']! as String);
          if (bytes.isNotEmpty && bytes.first == 0x12) {
            version['p'] = base64Encode([0x12, 0x7f, 0x41]);
          }
        }
      });
      final report = (await subject.receive([damaged])).dataOrNull!;
      expect(report.problems, isEmpty);

      final unreadable = source.issues();
      expect(unreadable.map((i) => i.id), ['store.unreadable']);
      final retry = unreadable.single.actions.single as ZenPlainIssueAction;
      expect(retry.label, t.startFailedRetry);

      // 2. Running the action reads nothing and writes nothing, and it does not hide the issue.
      expect((await retry.run()).isSuccess, isTrue);
      expect(source.issues().map((i) => i.id), ['store.unreadable']);

      // 3. A later version of the record that reads: the very next call to `issues` is clean, with
      // no second step. That call, which the banner and the list make after the action, is the retry.
      final repaired = payload(name, (version) {
        final vector = version['v']! as Map<String, Object?>;
        for (final device in vector.keys) {
          vector[device] = (vector[device]! as int) + 1;
        }
      });
      expect((await subject.receive([repaired])).isSuccess, isTrue);
      expect(source.issues(), isEmpty);
    },
  );
}
