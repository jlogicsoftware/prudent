import 'package:material_ui/material_ui.dart';
import 'package:intl/intl.dart';
import 'package:zen_ui_widgets/zen_ui_widgets.dart';

import 'package:prudent_proto/generated/prudent/v1/accounts.pb.dart';
import '../heading.dart';
import '../l10n/generated/prudent_localizations.dart';
import '../money.dart';
import 'unsettled_balance_note.dart';

/// Records an explicit, auditable balance correction against one currency of [account] (M1,
/// jlogicsoftware/prudent#53) — the reconciliation flow the acceptance criterion asks for, instead
/// of silently rewriting the account's opening balance.
///
/// The field the user fills in is the account's TRUE balance as they observe it (e.g. reading a
/// bank statement), never a delta: the server computes the difference against the current derived
/// balance and stores exactly that difference as its own auditable record.
class ReconcileAccount extends StatefulWidget {
  const ReconcileAccount({
    super.key,
    required this.account,
    required this.onSave,
    this.leftOut = 0,
  });

  /// How many entries [account]'s balances leave out while two devices disagree about them
  /// (ADR-113). Prudent Local refuses a correction until they are settled, so the form says so
  /// beside the balance it would correct.
  final int leftOut;

  final Account account;

  final void Function({
    required String currency,
    required String trueBalanceInput,
    required String date,
    required String note,
  })
  onSave;

  @override
  State<ReconcileAccount> createState() => _ReconcileAccountState();
}

class _ReconcileAccountState extends State<ReconcileAccount> {
  final _balanceController = TextEditingController();
  final _noteController = TextEditingController();
  DateTime _selectedDate = DateUtils.dateOnly(DateTime.now());
  String? _currency;

  List<String> get _currencies =>
      widget.account.balances.map((b) => b.currency).toSet().toList()..sort();

  CurrencyBalance? _selectedBalance() {
    for (final balance in widget.account.balances) {
      if (balance.currency == _currency) return balance;
    }
    return null;
  }

  void _invalid(String message) {
    final t = PrudentLocalizations.of(context);
    showDialog(
      context: context,
      builder:
          (ctx) => AlertDialog(
            title: Text(t.invalidInputTitle),
            content: Text(message),
            actions: [
              ZenButton(
                label: t.okay,
                variant: ZenButtonVariant.text,
                onPressed: () => Navigator.pop(ctx),
              ),
            ],
          ),
    );
  }

  void _submit() {
    final t = PrudentLocalizations.of(context);
    final canonical = normalizeAmount(_balanceController.text, maxFractionDigits: minorUnitDigits);
    final magnitude = canonical == null ? null : parseMinorUnits(canonical);
    if (magnitude == null || _currency == null) {
      _invalid(t.correctionsInvalidInput);
      return;
    }

    widget.onSave(
      currency: _currency!,
      trueBalanceInput: formatMinorUnits(magnitude),
      date: DateFormat('yyyy-MM-dd').format(_selectedDate),
      note: _noteController.text.trim(),
    );
    Navigator.pop(context);
  }

  @override
  void dispose() {
    _balanceController.dispose();
    _noteController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = PrudentLocalizations.of(context);
    _currency ??= _currencies.isNotEmpty ? _currencies.first : null;
    final currentBalance = _selectedBalance();
    final today = DateUtils.dateOnly(DateTime.now());

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(16, 48, 16, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Heading(t.correctionsTitle, style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 8),
          Text(t.correctionsExplanation, style: Theme.of(context).textTheme.bodySmall),
          const SizedBox(height: 16),
          if (_currencies.length > 1)
            ZenSelect<String>(
              label: t.correctionsCurrencyField,
              items: _currencies,
              itemLabel: (currency) => currency,
              value: _currency,
              onChanged: (value) => setState(() => _currency = value),
            ),
          if (currentBalance != null)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    t.correctionsCurrentBalance(
                      formatMinorUnits(currentBalance.amountMinor),
                      currentBalance.currency,
                    ),
                  ),
                  UnsettledBalanceNote(count: widget.leftOut),
                ],
              ),
            ),
          ZenAmountField(
            label: t.correctionsTrueBalanceField,
            controller: _balanceController,
            maxFractionDigits: minorUnitDigits,
          ),
          const SizedBox(height: 8),
          ZenDateField(
            label: t.correctionsDateField,
            value: _selectedDate,
            firstDate: DateTime(today.year - 1, today.month, today.day),
            lastDate: today,
            onChanged: (picked) {
              if (picked != null) setState(() => _selectedDate = picked);
            },
          ),
          const SizedBox(height: 8),
          ZenTextField(
            label: t.correctionsNoteField,
            controller: _noteController,
            maxLength: 200,
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              const Spacer(),
              ZenButton(
                label: t.cancel,
                onPressed: () => Navigator.pop(context),
                variant: ZenButtonVariant.text,
              ),
              ZenButton(label: t.correctionsSave, onPressed: _submit),
            ],
          ),
        ],
      ),
    );
  }
}
