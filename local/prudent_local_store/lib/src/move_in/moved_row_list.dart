import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:fixnum/fixnum.dart';
import 'package:meta/meta.dart';
import 'package:protobuf/protobuf.dart';

import '../../generated/prudent_local/v1/store.pb.dart';
import '../derived_ids.dart';

/// Which rows one move from an export wrote (ADR-198), as the store keeps it in [MovedRows] parts.
///
/// A row the server deleted leaves no trace in the next export, so a device that moved in an older
/// one and a device that moved in a newer one cannot tell, once they sync, a deleted row from one
/// only the first of them has. Two of these lists can: the row is in the older and not in the newer.
final class MovedRowList {
  MovedRowList._(this.move, this.owner, this.exportedAtMs, this.rows, this.recordSources);

  /// The move's id, the same on every device that moved the same export in.
  final String move;

  /// Whose export it was; only lists of one owner are compared.
  final String owner;

  /// When the server made the export.
  final int exportedAtMs;

  /// The ids written, by collection name.
  final Map<String, Set<String>> rows;

  /// For a record whose id was derived here, the id it had in the export.
  final Map<String, String> recordSources;

  /// The id the record [id] of this list had in the export.
  String sourceOf(String id) => recordSources[id] ?? id;

  /// The most ids one part holds: 16 bytes each, so a part stays near 320 KB.
  static const int idsPerPart = 20000;

  /// The name of the collection a store message lives in.
  static String collectionOf(GeneratedMessage row) => switch (row) {
    Account() => 'accounts',
    AccountCurrency() => 'account_currencies',
    Category() => 'categories',
    Record() => 'records',
    Transfer() => 'transfers',
    Plan() => 'plans',
    OccurrenceState() => 'occurrences',
    Budget() => 'budgets',
    Goal() => 'goals',
    _ => throw ArgumentError.value(row.runtimeType, 'row', 'is not a row a list names'),
  };

  /// The records that hold the list of [rows] written from [owner]'s export made at [exportedAtMs];
  /// none when the export carries no time, because nothing could say which of two lists is the newer.
  /// An export with no rows still has a list: everything was deleted.
  static List<MovedRows> write(
    int exportedAtMs,
    String owner,
    Map<String, List<String>> rows, {
    Map<String, String> recordSources = const {},
    @visibleForTesting int perPart = idsPerPart,
  }) {
    if (exportedAtMs <= 0) return const [];
    final all = [
      for (final collection in rows.keys.toList()..sort())
        for (final id in rows[collection]!.toList()..sort()) (collection, id),
    ];
    final digest = sha256.convert(
      utf8.encode(
        [
          '$owner $perPart',
          for (final (collection, id) in all) '$collection/$id ${recordSources[id] ?? ''}',
        ].join('\n'),
      ),
    );
    final move = DerivedIds.move(exportedAtMs, '$digest');
    final parts = max(1, (all.length + perPart - 1) ~/ perPart);
    return [
      for (var part = 1; part <= parts; part++)
        _part(
          MovedRows(
            id: DerivedIds.movedRows(move, part),
            move: move,
            exportedAtMs: Int64(exportedAtMs),
            part: part,
            parts: parts,
            owner: owner,
          ),
          all.skip((part - 1) * perPart).take(perPart),
          recordSources,
        ),
    ];
  }

  static MovedRows _part(
    MovedRows part,
    Iterable<(String, String)> rows,
    Map<String, String> recordSources,
  ) {
    part.rows.addAll(_sets(rows));
    final sources = BytesBuilder();
    for (final (collection, id) in rows) {
      if (collection != 'records') continue;
      if (recordSources[id] case final source?) {
        sources
          ..add(_bytes(id))
          ..add(_bytes(source));
      }
    }
    if (sources.isNotEmpty) part.recordSources = sources.takeBytes();
    return part;
  }

  /// The lists in [stored] whose every part is here. One that is still arriving is left out: what it
  /// does not name yet would look deleted.
  static List<MovedRowList> read(Iterable<MovedRows> stored) {
    final byMove = <String, List<MovedRows>>{};
    for (final part in stored) {
      (byMove[part.move] ??= []).add(part);
    }
    return [
      for (final MapEntry(key: move, value: parts) in byMove.entries)
        if (parts.length == parts.first.parts)
          MovedRowList._(move, parts.first.owner, parts.first.exportedAtMs.toInt(), _union(parts), {
            for (final part in parts)
              for (var at = 0; at + 32 <= part.recordSources.length; at += 32)
                _text(part.recordSources, at): _text(part.recordSources, at + 16),
          }),
    ];
  }

  static List<MovedRowSet> _sets(Iterable<(String, String)> rows) {
    final byCollection = <String, BytesBuilder>{};
    for (final (collection, id) in rows) {
      (byCollection[collection] ??= BytesBuilder()).add(_bytes(id));
    }
    return [
      for (final MapEntry(key: collection, value: ids) in byCollection.entries)
        MovedRowSet(collection: collection, ids: ids.takeBytes()),
    ];
  }

  static const String _hex = '0123456789abcdef';

  static List<int> _bytes(String id) => [
    for (var i = 0; i < 32; i += 2) int.parse(id.substring(i, i + 2), radix: 16),
  ];

  static String _text(List<int> bytes, int at) {
    final hex = Uint8List(32);
    for (var i = 0; i < 16; i++) {
      final byte = bytes[at + i];
      hex[2 * i] = _hex.codeUnitAt(byte >> 4);
      hex[2 * i + 1] = _hex.codeUnitAt(byte & 15);
    }
    return String.fromCharCodes(hex);
  }

  static Map<String, Set<String>> _union(List<MovedRows> parts) {
    final out = <String, Set<String>>{};
    for (final part in parts) {
      for (final set in part.rows) {
        final ids = out[set.collection] ??= {};
        final bytes = set.ids;
        for (var at = 0; at + 16 <= bytes.length; at += 16) {
          ids.add(_text(bytes, at));
        }
      }
    }
    return out;
  }
}
