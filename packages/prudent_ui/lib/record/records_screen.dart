import 'dart:developer' as developer;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:zen_core/zen_core.dart';
import 'package:zen_ui_widgets/zen_ui_widgets.dart';

import 'package:prudent_proto/generated/prudent/v1/records.pb.dart';
import '../empty_state_view.dart';
import '../l10n/generated/prudent_localizations.dart';
import '../load_error_view.dart';
import '../money.dart';
import '../providers.dart';
import 'add_record.dart';
import 'new_transfer.dart';
import 'records_filter_sheet.dart';
import 'records_list.dart';

class RecordsScreen extends ConsumerStatefulWidget {
  const RecordsScreen({super.key, this.onFailureAfterLeaving});

  static const routeName = '/records';

  /// Says [message] once this screen is gone. A deleted record's Undo stays on offer after
  /// another tab is chosen, so it can fail when there is no screen left to say so.
  final ValueChanged<String>? onFailureAfterLeaving;

  @override
  ConsumerState<RecordsScreen> createState() => _RecordsState();
}

class _RecordsState extends ConsumerState<RecordsScreen> {
  void _presentOverlay(Widget body) {
    showAdaptivePresentation<void>(context, builder: (_) => body);
  }

  void _openFilterOverlay() {
    _presentOverlay(const RecordsFilterSheet());
  }

  void _openAddTransferOverlay() {
    _presentOverlay(
      NewTransfer(
        onSave:
            ({
              required title,
              required fromAmountInput,
              required fromCurrency,
              required toAmountInput,
              required toCurrency,
              required date,
              required fromAccountId,
              required toAccountId,
            }) => ref
                .read(recordsProvider.notifier)
                .addTransfer(
                  CreateTransferRequest(
                    title: title,
                    fromAmountMinor: parseMinorUnits(fromAmountInput),
                    fromCurrency: fromCurrency,
                    date: date,
                    fromAccountId: fromAccountId,
                    toAccountId: toAccountId,
                    toAmountMinor: parseMinorUnits(toAmountInput),
                    toCurrency: toCurrency,
                  ),
                ),
      ),
    );
  }

  /// Deletes immediately, and says so only once the deletion has happened. A transfer leg takes
  /// the whole transfer with it, and a balance correction has its own route.
  ///
  /// Only an ordinary record offers undo, which re-creates it via a fresh POST that is answered
  /// with a new id (docs/implemented-plans/prudent-migration-plan.md "delete-with-undo"). The
  /// other two cannot be re-created from a row: a correction is asked for as a true balance, not
  /// as its difference, and a filtered list may hold only one side of a transfer.
  Future<void> _removeRecord(Record record) async {
    final t = PrudentLocalizations.of(context);
    final records = ref.read(recordsProvider.notifier);
    final onFailureAfterLeaving = widget.onFailureAfterLeaving;
    try {
      if (record.hasTransferId()) {
        await records.removeTransfer(record.transferId);
      } else if (record.isCorrection) {
        await records.removeCorrection(record.id);
      } else {
        await records.removeRecord(record.id);
      }
    } on ZenError catch (error, stackTrace) {
      developer.log(
        'Could not delete a record',
        name: 'prudent',
        level: 1000,
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) showZenMessage(context, t.recordsDeleteFailed);
      return;
    }
    if (!mounted) return;
    if (record.hasTransferId()) {
      showZenMessage(context, t.transfersDeleted);
      return;
    }
    if (record.isCorrection) {
      showZenMessage(context, t.correctionsDeleted);
      return;
    }
    showZenMessage(
      context,
      t.recordsDeleted,
      actionLabel: t.recordsUndo,
      onAction: () async {
        try {
          await records.restoreRecord(
            CreateRecordRequest(
              title: record.title,
              amountMinor: record.amountMinor,
              date: record.date,
              categoryId: record.categoryId,
              accountId: record.accountId,
              currency: record.currency,
              payee: record.payee,
              note: record.note,
            ),
          );
        } on ZenError catch (error, stackTrace) {
          developer.log(
            'Could not restore a record',
            name: 'prudent',
            level: 1000,
            error: error,
            stackTrace: stackTrace,
          );
          if (mounted) {
            showZenMessage(context, t.recordsRestoreFailed);
          } else {
            onFailureAfterLeaving?.call(t.recordsRestoreFailed);
          }
        }
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final recordsAsync = ref.watch(recordsProvider);
    final filterActive = !ref.watch(recordFilterProvider).isEmpty;
    final t = PrudentLocalizations.of(context);

    return ZenPageScaffold(
      title: t.appTitle,
      actions: [
        ZenIconButton(
          icon: filterActive ? Icons.filter_alt : Icons.filter_alt_outlined,
          label:
              filterActive
                  ? t.recordsFilterActiveTooltip
                  : t.recordsFilterTooltip,
          onPressed: _openFilterOverlay,
        ),
        ZenIconButton(
          icon: Icons.swap_horiz,
          label: t.transfersNewTitle,
          onPressed: _openAddTransferOverlay,
        ),
        ZenIconButton(
          icon: Icons.add,
          label: t.addRecordTooltip,
          onPressed: () => showAddRecord(context, ref),
        ),
      ],
      body: recordsAsync.when(
        loading: () => const Center(child: ZenProgressIndicator()),
        error:
            (error, stack) => LoadErrorView(
              message: t.recordsLoadError,
              error: error,
              stackTrace: stack,
              onRetry: () => ref.invalidate(recordsProvider),
            ),
        data: (records) {
          if (records.isEmpty && filterActive) {
            return Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(t.recordsFilterEmpty),
                  const SizedBox(height: 8),
                  ZenButton(
                    label: t.recordsFilterClearAll,
                    onPressed:
                        () => ref.read(recordFilterProvider.notifier).clear(),
                    variant: ZenButtonVariant.text,
                  ),
                ],
              ),
            );
          }
          if (records.isEmpty) {
            return EmptyStateView(
              message: t.recordsEmpty,
              actionLabel: t.addRecordTooltip,
              onAction: () => showAddRecord(context, ref),
            );
          }
          return RecordsList(records: records, onRemoveRecord: _removeRecord);
        },
      ),
    );
  }
}
