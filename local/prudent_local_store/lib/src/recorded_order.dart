import 'dart:math' as math;

import 'package:prudent_local_core/prudent_local_core.dart';

import '../generated/prudent_local/v1/store.pb.dart';

/// The order the envelope history was recorded in (ADR-141).
///
/// The server numbers an entry as its database inserts it (ADR-139). Several devices share no such
/// counter, so an entry carries `GoalAllocation.recorded_order`: the time on the writing device's
/// clock in milliseconds, **raised above every entry it was recorded after**. So an entry is written
/// above everything its device held — two in one millisecond, a clock stepped back and an entry from
/// a device whose clock runs ahead included — and entries two devices wrote apart, which have no
/// common order of recording, fall by what their clocks said. A repair (ADR-120) is numbered above
/// the entries it compensates only: all its goal's, or for an undo of repairs made apart the repairs and
/// what they read (ADR-185), so an undo can stand below a person's entry recorded before it.
///
/// One exception: a later move's larger numbers can lift an older entry above one this device
/// recorded afterwards, where its clock was not past it.
///
/// The number is a sort key and nothing else: no screen shows it and the wire does not carry it. The
/// time a person reads stays `created_at_ms`, as the clock said it. One entry numbered twice merges
/// to the larger number without a question (`StorePolicies.goalAllocations`).
abstract final class RecordedOrder {
  /// No clock says a time later than this. The move refuses one; an earlier build's move did not, so
  /// a store may hold an entry from a hand-edited export with any 64-bit time.
  static const int latestTimeMs = 1 << 62;

  /// [entry]'s place: its number, or for an entry written without one (an earlier build, before
  /// ADR-141) its creation time, which is what ordered it then — held to [latestTimeMs], so that
  /// there is always a number above it. Stored entries are never rewritten.
  static int of(GoalAllocation entry) => entry.recordedOrder.isZero
      ? math.min(entry.createdAtMs.toInt(), latestTimeMs)
      : entry.recordedOrder.toInt();

  /// The number of an entry recorded at [atMs] after one numbered [previous].
  ///
  /// Throws [MoneyOverflow] when there is no number above [previous]: wrapping round would put the
  /// newest entry at the bottom without a word.
  static int next(int previous, int atMs) => math.max(atMs, addExact(previous, 1));

  /// The number of an entry recorded at [atMs] by a writer that holds [held].
  static int after(Iterable<GoalAllocation> held, int atMs) =>
      held.fold(atMs, (number, entry) => next(of(entry), number));

  /// The history's order: newest recorded first. Two entries with one number were written apart;
  /// the later clock goes first, then the id, so every device lists them alike.
  static int newestFirst(GoalAllocation a, GoalAllocation b) {
    final byNumber = of(b).compareTo(of(a));
    if (byNumber != 0) return byNumber;
    final byTime = b.createdAtMs.compareTo(a.createdAtMs);
    return byTime != 0 ? byTime : a.id.compareTo(b.id);
  }
}
