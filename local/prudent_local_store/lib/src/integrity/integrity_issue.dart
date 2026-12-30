import 'package:meta/meta.dart';
import 'package:zen_core/zen_core.dart';

/// A rule across records that the store, as it stands now, breaks — found after a merge (or a local
/// write) by an `IntegrityCheck`, and shown to the person beside the store's own conflicts.
///
/// It is data, not words: the Local app (unit 9) turns each into a `zen_ui_store` `ZenIssue`, with
/// a title, a description and button labels chosen by [code] in the person's language — `id` maps to
/// `ZenIssue.id`, each [IntegrityAction] to a `ZenIssueAction` whose `run` it already has the shape
/// of. Nothing about it is fixed silently (ADR-102): it leaves the list only when a check no longer
/// finds it, after the person acted on this device or another.
@immutable
final class IntegrityIssue {
  /// Stable for as long as the problem is the same one: the [code] and the records it is about, never
  /// an amount, a name or an account number, so it can be logged.
  final String id;

  /// What rule is broken, as a dotted code (`reference.record_account_missing`); the app's words are
  /// chosen by it.
  final String code;

  /// The collection of the record the issue is about.
  final String collection;

  /// The record the issue is about.
  final String recordId;

  /// Ids and codes the words may name (`accountId`, `currency`) — never free text from a record.
  final Map<String, String> facts;

  /// What the person can do about it; never empty.
  final List<IntegrityAction> actions;

  /// Creates an issue; a check builds these.
  IntegrityIssue({
    required this.code,
    required this.collection,
    required this.recordId,
    this.facts = const {},
    required this.actions,
    String? key,
  }) : id = '$code:$collection/${key ?? recordId}' {
    if (actions.isEmpty) {
      throw ArgumentError.value(
        actions,
        'actions',
        'an issue without an action leaves nothing to do',
      );
    }
  }

  @override
  String toString() => 'IntegrityIssue($id, $facts, ${actions.map((a) => a.code).toList()})';
}

/// The refusals a repair makes on its own account, beyond the store's rules: a [ZenConflictError]
/// carrying one of these codes in `internalData['code']`, so the app can say it in the person's
/// language.
abstract final class IntegrityRefusals {
  /// A repair that removes one record of a group found none of the group's others left, so removing
  /// it would have removed the last one.
  static const String groupGone = 'integrity.group_gone';

  /// A repair was offered for a state that no longer holds: another device settled the issue, or
  /// changed the record, since it was shown, so the repair would have undone that.
  static const String issueGone = 'integrity.issue_gone';

  /// The error that carries [issueGone]. A repair returns it from its precondition, and
  /// [IntegrityAction.run] answers it for a record that is gone, which jZen reports itself.
  static const ZenError issueGoneError = ZenConflictError(
    'This was settled or changed on another device, so nothing was changed; look at it again.',
    internalData: {'code': issueGone},
  );

  /// The account or category the person chose for a repair is no longer one a record or plan can be
  /// moved to: another device deleted it, archived it or made it inactive, or its direction no
  /// longer takes the amount. Nothing was changed.
  static const String targetGone = 'integrity.target_gone';

  /// The error that carries [targetGone].
  static const ZenError targetGoneError = ZenConflictError(
    'What you chose is gone or can no longer take this, so nothing was changed; look at it again.',
    internalData: {'code': targetGone},
  );

  /// A repair of a balance found a change to it that two devices disagree about, still waiting for
  /// the person.
  static const String unsettled = 'integrity.unsettled';

  /// A repair of a goal found that an entry an earlier repair lists has not arrived from another device
  /// yet, so its amount would be wrong (ADR-186). Nothing was changed.
  static const String entriesMissing = 'integrity.entries_missing';

  /// The error that carries [entriesMissing].
  static const ZenError entriesMissingError = ZenConflictError(
    "Some of this goal's entries have not arrived yet, so nothing was changed; sync and try again.",
    internalData: {'code': entriesMissing},
  );

  /// A repair of an occurrence found its payment, or its skip, in a conflict two devices have not
  /// settled yet. Nothing was changed. Not [unsettled], whose words speak of a balance.
  static const String paymentUnsettled = 'integrity.payment_unsettled';

  /// A repair that removes several rows found something it does not remove still using one of them:
  /// a record on an account, a plan in a category (ADR-198). Nothing was changed.
  static const String stillUsed = 'integrity.still_used';

  /// The error that carries [stillUsed].
  static const ZenError stillUsedError = ZenConflictError(
    'Something added on a device still uses one of these, so nothing was changed.',
    internalData: {'code': stillUsed},
  );
}

/// One thing the person can do about an [IntegrityIssue].
///
/// Most actions take no input. One that needs the person to pick something names the candidates in
/// [choices] (record ids; the app shows them by name), and one that needs a word from them — a name
/// for a record being re-created — sets [needsText]; the app asks before calling [run] with it.
@immutable
final class IntegrityAction {
  /// What the action does, as a code the app words (`delete_record`, `move_to_account`).
  final String code;

  /// The ids the person chooses among, or null when the action takes no choice.
  final List<String>? choices;

  /// Whether the action needs a short text from the person.
  final bool needsText;

  final Future<ZenResult<Object?>> Function(String? input) _run;

  /// An action that needs nothing from the person.
  IntegrityAction.now(this.code, Future<ZenResult<Object?>> Function() run)
    : choices = null,
      needsText = false,
      _run = ((_) => run());

  /// An action that applies one of [choices], which must not be empty.
  IntegrityAction.choose(
    this.code,
    List<String> choices,
    Future<ZenResult<Object?>> Function(String choice) run,
  ) : choices = List.unmodifiable(choices),
      needsText = false,
      _run = ((input) => run(input!)) {
    if (choices.isEmpty) throw ArgumentError.value(choices, 'choices', 'offers nothing to choose');
  }

  /// An action that needs a short text from the person.
  IntegrityAction.withText(this.code, Future<ZenResult<Object?>> Function(String text) run)
    : choices = null,
      needsText = true,
      _run = ((input) => run(input!));

  /// Runs the action. [input] is one of [choices], or the person's text when [needsText], and absent
  /// otherwise; anything else is refused without writing.
  Future<ZenResult<Object?>> run([String? input]) {
    final choices = this.choices;
    if (choices != null && !choices.contains(input)) {
      return Future.value(ZenResult.err(ZenValidationError('"$input" is not one of the choices.')));
    }
    if (needsText && (input == null || input.trim().isEmpty)) {
      return Future.value(ZenResult.err(const ZenValidationError('This action needs a text.')));
    }
    if (choices == null && !needsText && input != null) {
      return Future.value(ZenResult.err(const ZenValidationError('This action takes no input.')));
    }
    return _run(input).then(_settled);
  }

  /// A repair whose record is no longer there was settled elsewhere: jZen answers a delete or a
  /// read of a record that is absent with its own bare [ZenNotFoundError], before any precondition
  /// runs, which names no rule and which the app could not word. It becomes the refusal every other
  /// stale repair gives ([IntegrityRefusals.issueGone]). An error that carries a status or a code of
  /// its own passes unchanged.
  static ZenResult<Object?> _settled(ZenResult<Object?> result) {
    if (result case ZenFailure(:final error)
        when error is ZenNotFoundError &&
            error.internalData?['status'] == null &&
            error.internalData?['code'] == null) {
      return ZenResult.err(IntegrityRefusals.issueGoneError);
    }
    return result;
  }
}
