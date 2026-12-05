import '../core/sync_problem.dart';
import '../l10n/generated/local_localizations.dart';

/// The sentence for [problem] in the person's language. Never the error's own text, which is English
/// and for whoever builds the app (ADR-161, ADR-147); the session logs that.
String syncProblemText(LocalLocalizations t, SyncProblem problem) =>
    switch (problem) {
      SyncProblem.refusedByBuild => t.syncRefusedByBuild,
      SyncProblem.couldNotStart => t.syncCouldNotStart,
    };
