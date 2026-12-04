import 'package:fixnum/fixnum.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:zen_core/zen_core.dart';
import 'package:zen_ui_widgets/zen_ui_widgets.dart';

import 'package:prudent_proto/generated/prudent/v1/accounts.pb.dart';
import 'package:prudent_proto/generated/prudent/v1/categories.pb.dart';
import 'package:prudent_proto/generated/prudent/v1/plans.pb.dart';
import '../category/selectable_categories.dart';
import '../l10n/generated/prudent_localizations.dart';
import '../log_failure.dart';
import '../money.dart';
import '../providers.dart';
import 'plan_end_kind.dart';
import 'plan_figures.dart';
import 'plan_save_error.dart';
import 'plan_time_zones.dart';

/// Creates a planned transaction, or edits [plan] (M2, ADR-037; M5, ADR-054): what it is, how much,
/// on which account and category, when it repeats and ends, in which time zone, and whether to
/// remind the person and how many days ahead.
///
/// An edit is a full replacement on the wire, so it sends every field it shows — including the
/// reminder it read, which an absent one would reset — and a cleared payee or note is cleared. A
/// plan is saved only through [PlanActions], so the device's notifications follow the change
/// (ADR-057).
///
/// The amount field holds a magnitude and the expense / income toggle supplies the sign, as the record
/// form does. The currency is the account's, chosen among the currencies it holds.
///
/// The form stays open when saving is refused, with a localized sentence about it
/// ([planSaveErrorText]): closing it would throw away what the person typed for a reason they never
/// saw.
class PlanForm extends ConsumerStatefulWidget {
  const PlanForm({super.key, this.plan});

  final Plan? plan;

  @override
  ConsumerState<PlanForm> createState() => _PlanFormState();
}

class _PlanFormState extends ConsumerState<PlanForm> {
  final _formKey = GlobalKey<FormState>();
  final _title = TextEditingController();
  final _amount = TextEditingController();
  final _payee = TextEditingController();
  final _note = TextEditingController();
  final _interval = TextEditingController(text: '1');
  final _count = TextEditingController(text: '12');

  bool _isExpense = true;
  String? _accountId;
  String? _currency;
  String? _categoryId;
  RecurrenceFrequency _frequency = RecurrenceFrequency.RECURRENCE_FREQUENCY_MONTHLY;
  late DateTime _start = DateUtils.dateOnly(DateTime.now());
  PlanEndKind _endKind = PlanEndKind.never;
  DateTime? _until;
  String? _zone;
  bool _reminderOn = false;
  int _leadDays = planDefaultLeadDays;

  String? _amountError;
  String? _intervalError;
  String? _countError;
  String? _untilError;
  String? _zoneError;
  ZenError? _failure;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    final plan = widget.plan;
    if (plan == null) return;
    final amount = plan.amountMinor;
    _title.text = plan.title;
    _isExpense = amount.isNegative;
    _amount.text = formatMinorUnits(amount.isNegative ? -amount : amount);
    _payee.text = plan.hasPayee() ? plan.payee : '';
    _note.text = plan.hasNote() ? plan.note : '';
    _accountId = plan.accountId;
    _currency = plan.currency;
    _categoryId = plan.categoryId;
    final recurrence = plan.recurrence;
    _frequency = recurrence.frequency;
    _start = DateUtils.dateOnly(DateTime.tryParse(recurrence.startDate) ?? DateTime.now());
    if (recurrence.interval > 0) _interval.text = '${recurrence.interval}';
    switch (recurrence.whichEnd()) {
      case Recurrence_End.untilDate:
        _endKind = PlanEndKind.onDate;
        final until = DateTime.tryParse(recurrence.untilDate);
        _until = until == null ? null : DateUtils.dateOnly(until);
      case Recurrence_End.occurrenceCount:
        _endKind = PlanEndKind.afterCount;
        _count.text = '${recurrence.occurrenceCount}';
      case Recurrence_End.notSet:
        break;
    }
    _zone = recurrence.timeZone;
    _reminderOn = plan.reminder.enabled;
    _leadDays = planLeadDays(plan.reminder);
  }

  @override
  void dispose() {
    _title.dispose();
    _amount.dispose();
    _payee.dispose();
    _note.dispose();
    _interval.dispose();
    _count.dispose();
    super.dispose();
  }

  /// The accounts a plan can be paid from: the ones that hold at least one currency.
  static List<Account> _usable(List<Account> accounts) => [
    for (final account in accounts)
      if (account.balances.isNotEmpty) account,
  ];

  void _chooseAccount(Account account) {
    _accountId = account.id;
    final currencies = [for (final balance in account.balances) balance.currency];
    if (!currencies.contains(_currency)) _currency = currencies.first;
  }

  Future<void> _submit(PrudentLocalizations t) async {
    final canonical = normalizeAmount(
      _amount.text,
      maxFractionDigits: minorUnitDigits,
      allowNegative: false,
    );
    final magnitude = canonical == null ? null : parseMinorUnits(canonical);
    final amountValid = magnitude != null && magnitude > Int64.ZERO;

    final repeats = planRepeats(_frequency);
    final interval = int.tryParse(_interval.text.trim());
    final intervalValid = !repeats || (interval != null && interval >= 1 && interval <= planMaxInterval);
    final count = int.tryParse(_count.text.trim());
    final countValid =
        !repeats ||
        _endKind != PlanEndKind.afterCount ||
        (count != null && count >= 1 && count <= planMaxOccurrenceCount);
    final untilMissing = repeats && _endKind == PlanEndKind.onDate && _until == null;
    final untilEarly = repeats && _endKind == PlanEndKind.onDate && _until != null && _until!.isBefore(_start);

    setState(() {
      _amountError = amountValid ? null : t.planAmountInvalid;
      _intervalError = intervalValid ? null : t.planIntervalInvalid;
      _countError = countValid ? null : t.planCountInvalid;
      _untilError = untilMissing || untilEarly ? t.planUntilBeforeStart : null;
      _zoneError = _zone == null ? t.planTimeZoneRequired : null;
    });
    if (!_formKey.currentState!.validate() ||
        !amountValid ||
        !intervalValid ||
        !countValid ||
        untilMissing ||
        untilEarly ||
        _zone == null ||
        _accountId == null ||
        _currency == null ||
        _categoryId == null) {
      return;
    }

    final signed = _isExpense ? -magnitude : magnitude;
    final fmt = DateFormat('yyyy-MM-dd');
    final recurrence = Recurrence(
      frequency: _frequency,
      interval: repeats ? interval : null,
      startDate: fmt.format(_start),
      timeZone: _zone,
      untilDate: repeats && _endKind == PlanEndKind.onDate ? fmt.format(_until!) : null,
      occurrenceCount: repeats && _endKind == PlanEndKind.afterCount ? count : null,
    );
    final reminder = Reminder(enabled: _reminderOn, leadDays: _leadDays);
    final title = _title.text.trim();
    final payee = _payee.text.trim().isEmpty ? null : _payee.text.trim();
    final note = _note.text.trim().isEmpty ? null : _note.text.trim();

    final actions = ref.read(planActionsProvider);
    setState(() {
      _saving = true;
      _failure = null;
    });
    try {
      final plan = widget.plan;
      if (plan == null) {
        await actions.create(
          CreatePlanRequest(
            title: title,
            amountMinor: signed,
            currency: _currency,
            accountId: _accountId,
            categoryId: _categoryId,
            payee: payee,
            note: note,
            recurrence: recurrence,
            reminder: reminder,
          ),
        );
      } else {
        await actions.update(
          plan.id,
          UpdatePlanRequest(
            title: title,
            amountMinor: signed,
            currency: _currency,
            accountId: _accountId,
            categoryId: _categoryId,
            payee: payee,
            note: note,
            recurrence: recurrence,
            reminder: reminder,
          ),
        );
      }
      if (mounted) Navigator.pop(context);
    } on ZenError catch (error) {
      logFailure('Saving a planned transaction failed.', error);
      if (!mounted) return;
      // A refusal can mean the plans on screen are out of date.
      ref.invalidate(plansProvider);
      setState(() {
        _saving = false;
        _failure = error;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = PrudentLocalizations.of(context);
    final editing = widget.plan != null;
    final accountsAsync = ref.watch(accountsProvider);
    final categoriesAsync = ref.watch(categoriesProvider);
    // Until both are read the form cannot say "add an account first": that would be false while they
    // load and when they failed to.
    final loaded = accountsAsync.hasValue && categoriesAsync.hasValue;
    final accounts = _usable(accountsAsync.value ?? const <Account>[]);
    final categories = selectableCategories(
      categoriesAsync.value ?? const <Category>[],
      keep: widget.plan?.categoryId,
      expense: _isExpense,
    );
    final deviceZone = ref.watch(deviceTimeZoneProvider).value;
    // A new plan starts in the device's own zone, once it is known and until one is chosen.
    if (!editing && _zone == null && deviceZone != null) _zone = deviceZone;

    // Switching between expense and income changes the list; a pick that is no longer offered gives
    // way to the first one that is, as the record form does (jlogicsoftware/prudent#229).
    if (!categories.any((c) => c.id == _categoryId)) {
      _categoryId = categories.isNotEmpty ? categories.first.id : null;
    }
    if (!accounts.any((a) => a.id == _accountId) && accounts.isNotEmpty) {
      _chooseAccount(accounts.first);
    }
    final account = accounts.where((a) => a.id == _accountId).firstOrNull;
    final currencies = [for (final balance in account?.balances ?? const <CurrencyBalance>[]) balance.currency];
    final repeats = planRepeats(_frequency);
    final blocked = !loaded || accounts.isEmpty || categories.isEmpty;

    return Form(
      key: _formKey,
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              editing ? t.planEditTitle : t.planNew,
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 16),
            if (!loaded)
              accountsAsync.hasError || categoriesAsync.hasError
                  ? Text(t.plansLoadError, style: Theme.of(context).textTheme.bodyLarge)
                  : const Center(child: ZenProgressIndicator())
            else if (accounts.isEmpty)
              Text(t.planNoAccount, style: Theme.of(context).textTheme.bodyLarge)
            else if (categories.isEmpty)
              Text(t.planNoCategory, style: Theme.of(context).textTheme.bodyLarge)
            else ...[
              ZenTextField(
                label: t.recordsTitleField,
                controller: _title,
                maxLength: 50,
                validator: (value) => (value ?? '').trim().isEmpty ? t.planTitleRequired : null,
              ),
              const SizedBox(height: 8),
              ZenSegmentedControl<bool>(
                segments: [
                  ZenSegment(value: true, label: t.recordsExpense),
                  ZenSegment(value: false, label: t.recordsIncome),
                ],
                selected: _isExpense,
                onChanged: (value) => setState(() => _isExpense = value),
              ),
              const SizedBox(height: 16),
              ZenAmountField(
                label: '${t.recordsAmountField} (${_currency ?? ''})',
                controller: _amount,
                maxFractionDigits: minorUnitDigits,
                allowNegative: false,
                errorText: _amountError,
              ),
              const SizedBox(height: 16),
              ZenSelect<String>(
                label: t.recordsAccountField,
                items: [for (final a in accounts) a.id],
                itemLabel: (id) => accounts.firstWhere((a) => a.id == id).name,
                value: _accountId,
                onChanged: (id) => setState(() => _chooseAccount(accounts.firstWhere((a) => a.id == id))),
              ),
              if (currencies.length > 1) ...[
                const SizedBox(height: 16),
                ZenSelect<String>(
                  label: t.planCurrencyField,
                  items: currencies,
                  itemLabel: (c) => c,
                  value: _currency,
                  onChanged: (value) => setState(() => _currency = value),
                ),
              ],
              const SizedBox(height: 16),
              ZenSelect<String>(
                label: t.recordsCategoryField,
                items: [for (final c in categories) c.id],
                itemLabel: (id) => categories.firstWhere((c) => c.id == id).title.toUpperCase(),
                value: _categoryId,
                onChanged: (value) => setState(() => _categoryId = value),
              ),
              const SizedBox(height: 16),
              ZenDateField(
                label: t.planStartField,
                value: _start,
                onChanged: (value) {
                  if (value != null) setState(() => _start = value);
                },
              ),
              const SizedBox(height: 16),
              ZenSelect<RecurrenceFrequency>(
                label: t.planFrequencyField,
                items: planFrequencyChoices,
                itemLabel: (f) => planFrequencyLabel(t, f),
                value: _frequency,
                onChanged: (value) => setState(() => _frequency = value),
              ),
              if (repeats) ...[
                const SizedBox(height: 16),
                ZenTextField(
                  label: t.planIntervalField(planFrequencyUnit(t, _frequency)),
                  controller: _interval,
                  keyboardType: TextInputType.number,
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                  errorText: _intervalError,
                ),
                const SizedBox(height: 16),
                ZenSelect<PlanEndKind>(
                  label: t.planEndField,
                  items: PlanEndKind.values,
                  itemLabel:
                      (kind) => switch (kind) {
                        PlanEndKind.never => t.planEndNever,
                        PlanEndKind.onDate => t.planEndOnDate,
                        PlanEndKind.afterCount => t.planEndAfterCount,
                      },
                  value: _endKind,
                  onChanged: (value) => setState(() => _endKind = value),
                ),
                if (_endKind == PlanEndKind.onDate) ...[
                  const SizedBox(height: 16),
                  ZenDateField(
                    label: t.planUntilField,
                    value: _until,
                    errorText: _untilError,
                    onChanged: (value) => setState(() => _until = value),
                  ),
                ],
                if (_endKind == PlanEndKind.afterCount) ...[
                  const SizedBox(height: 16),
                  ZenTextField(
                    label: t.planCountField,
                    controller: _count,
                    keyboardType: TextInputType.number,
                    inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                    errorText: _countError,
                  ),
                ],
              ],
              const SizedBox(height: 16),
              ZenSelect<String>(
                label: t.planTimeZoneField,
                items: planTimeZoneOptions([_zone, deviceZone]),
                itemLabel: (zone) => zone,
                value: _zone,
                errorText: _zoneError,
                onChanged: (value) => setState(() => _zone = value),
              ),
              const SizedBox(height: 4),
              Text(t.planTimeZoneHint, style: Theme.of(context).textTheme.bodySmall),
              const SizedBox(height: 16),
              ZenSwitchRow(
                label: t.planReminderSwitch,
                value: _reminderOn,
                onChanged: (value) => setState(() => _reminderOn = value),
              ),
              if (_reminderOn) ...[
                const SizedBox(height: 8),
                ZenSelect<int>(
                  label: t.planReminderLeadField,
                  items: planLeadDayChoices,
                  itemLabel: t.planLeadTime,
                  value: _leadDays,
                  onChanged: (value) => setState(() => _leadDays = value),
                ),
              ],
              const SizedBox(height: 16),
              ZenTextField(label: t.recordsPayeeField, controller: _payee, maxLength: 100),
              const SizedBox(height: 8),
              ZenTextField(label: t.recordsNoteField, controller: _note, maxLength: 280, maxLines: 2),
              if (_failure != null) ...[
                const SizedBox(height: 16),
                Text(
                  planSaveErrorText(t, _failure!),
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ],
            ],
            const SizedBox(height: 24),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                ZenButton(
                  label: t.cancel,
                  variant: ZenButtonVariant.text,
                  onPressed: () => Navigator.pop(context),
                ),
                const SizedBox(width: 8),
                ZenButton(
                  label: t.planSave,
                  isLoading: _saving,
                  onPressed: blocked ? null : () => _submit(t),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
