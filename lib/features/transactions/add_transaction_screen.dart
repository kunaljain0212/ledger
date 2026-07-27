import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/money/money.dart';
import '../../core/money/money_formatter.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/app_typography.dart';
import '../../data/firestore/firebase_providers.dart';
import '../../data/ledger_repository.dart';
import '../../data/providers.dart';
import '../../domain/enums.dart';
import '../../domain/models/account.dart';
import '../../domain/models/ledger_transaction.dart';
import '../../domain/models/tag.dart';
import '../../widgets/sheets.dart';

/// Arguments for the Add screen, passed via the router's `extra`.
/// - [edit]: update an existing transaction in place (id preserved).
/// - [template]: prefill the fields but save as a NEW transaction (Duplicate).
/// Both null → a blank new-transaction flow.
class AddTransactionArgs {
  const AddTransactionArgs({this.edit, this.template, this.initialKind});
  final LedgerTransaction? edit;
  final LedgerTransaction? template;

  /// Preselects the entry kind for a blank flow (from Home quick actions). One
  /// of expense/income/transfer; ignored when [edit] or [template] is set.
  final TransactionKind? initialKind;
}

/// The highest-frequency flow: amount-first, keypad always up, two taps from
/// open to saved. Card expenses show the projected outstanding before saving;
/// card bill payments are routed to Transfer, never Expense.
///
/// Save persists atomically through [TransactionWriter] when signed in, so the
/// ledger row and the affected sub-account balances commit together. In edit
/// mode ([AddTransactionArgs.edit]) Save re-diffs the balance effects via
/// [TransactionWriter.update]; otherwise it creates a new row.
class AddTransactionScreen extends ConsumerStatefulWidget {
  const AddTransactionScreen({super.key, this.onClose, this.args});
  final VoidCallback? onClose;
  final AddTransactionArgs? args;

  @override
  ConsumerState<AddTransactionScreen> createState() => _AddTransactionScreenState();
}

class _AddTransactionScreenState extends ConsumerState<AddTransactionScreen> {
  TransactionKind _type = TransactionKind.expense;

  /// Raw keypad entry in major units, optionally with one '.' and up to two
  /// decimal digits (paise), e.g. '0', '120', '99.5', '99.99'.
  String _amount = '0';
  final TextEditingController _titleCtrl = TextEditingController();
  final TextEditingController _descCtrl = TextEditingController();
  String? _sourceSubId;
  String? _destSubId;
  String? _tagId;
  DateTime _date = DateTime.now();
  bool _saving = false;

  /// Snapshot of the form taken once it is fully initialised; used to detect
  /// a dirty form when cancelling.
  String? _baseline;

  /// Non-null when editing an existing row (its effects are reversed on save).
  LedgerTransaction? _editing;

  /// True when prefilled from an edit/duplicate seed (skip auto-defaults).
  bool _seeded = false;

  bool get _isEditing => _editing != null;

  @override
  void initState() {
    super.initState();
    // Prefill from an edited or duplicated transaction.
    final seed = widget.args?.edit ?? widget.args?.template;
    if (seed != null) {
      _seeded = true;
      _editing = widget.args?.edit; // only edit mode updates in place
      _type = seed.kind;
      _amount = _amountStringFromMinor(seed.amountMinor);
      _titleCtrl.text = seed.title;
      _descCtrl.text = seed.description ?? '';
      _tagId = seed.tagId;
      _date = seed.date;
      switch (seed.kind) {
        case TransactionKind.income:
        case TransactionKind.refund:
        case TransactionKind.adjustment:
          // Money lives in `destination` for these kinds; the single picker
          // shows the target account.
          _sourceSubId = seed.destination?.subAccountId;
        case TransactionKind.transfer:
          _sourceSubId = seed.source?.subAccountId;
          _destSubId = seed.destination?.subAccountId;
        case TransactionKind.expense:
          _sourceSubId = seed.source?.subAccountId;
      }
    } else if (widget.args?.initialKind != null) {
      _type = widget.args!.initialKind!;
    }
  }

  @override
  void dispose() {
    _titleCtrl.dispose();
    _descCtrl.dispose();
    super.dispose();
  }

  /// Renders minor units back into the keypad string, preserving paise
  /// (`12345` → `'123.45'`, `12300` → `'123'`).
  static String _amountStringFromMinor(int minor) {
    if (minor <= 0) return '0';
    final rupees = minor ~/ 100;
    final paise = minor % 100;
    if (paise == 0) return rupees.toString();
    return '$rupees.${paise.toString().padLeft(2, '0')}';
  }

  bool get _isTransfer => _type == TransactionKind.transfer;
  bool get _isIncome => _type == TransactionKind.income;

  /// Kinds whose money lives in `destination` and use the single account
  /// picker (income, refund, adjustment).
  bool get _isDestinationKind =>
      _type == TransactionKind.income ||
      _type == TransactionKind.refund ||
      _type == TransactionKind.adjustment;

  /// The entered amount in minor units (paise), without truncation.
  int get _amountMinor {
    final dot = _amount.indexOf('.');
    final intPart = dot < 0 ? _amount : _amount.substring(0, dot);
    final fracPart = (dot < 0 ? '' : _amount.substring(dot + 1)).padRight(2, '0');
    final rupees = int.tryParse(intPart.isEmpty ? '0' : intPart) ?? 0;
    final paise = int.tryParse(fracPart) ?? 0;
    return rupees * 100 + paise;
  }

  bool get _canSave =>
      _amountMinor > 0 &&
      !_saving &&
      _sourceSubId != null &&
      (!_isTransfer || (_destSubId != null && _destSubId != _sourceSubId));

  String get _amtLabel => switch (_type) {
        TransactionKind.income => 'AMOUNT RECEIVED',
        TransactionKind.transfer => 'AMOUNT TO MOVE',
        _ => 'AMOUNT SPENT',
      };

  /// Max digits in the rupee (integer) part of the entry.
  static const int _maxIntDigits = 9;

  void _tap(String k) {
    setState(() {
      if (k == '⌫') {
        _amount = _amount.length <= 1 ? '0' : _amount.substring(0, _amount.length - 1);
      } else if (k == '.') {
        if (!_amount.contains('.')) _amount = '$_amount.';
      } else if (k == '00') {
        _appendDigit('0');
        _appendDigit('0');
      } else {
        _appendDigit(k);
      }
    });
  }

  /// Appends a single digit, enforcing max 2 decimal digits and a capped
  /// integer part.
  void _appendDigit(String d) {
    final dot = _amount.indexOf('.');
    if (dot >= 0) {
      if (_amount.length - dot - 1 < 2) _amount += d;
    } else if (_amount == '0') {
      _amount = d;
    } else if (_amount.length < _maxIntDigits) {
      _amount += d;
    }
  }

  /// Default the source/tag from the repository the first time we build.
  void _ensureDefaults(LedgerRepository repo) {
    _sourceSubId ??= _firstAssetSub(repo)?.id;
    _destSubId ??= _firstAssetSub(repo, exclude: _sourceSubId)?.id;
    _tagId ??= repo.tags
            .where((t) => t.name == 'Groceries')
            .firstOrNull
            ?.id ??
        repo.tags.firstOrNull?.id;
  }

  SubAccount? _firstAssetSub(LedgerRepository repo, {String? exclude}) {
    for (final a in repo.accounts) {
      if (a.isLiability) continue;
      for (final s in repo.subsOf(a.id)) {
        if (s.id != exclude) return s;
      }
    }
    return null;
  }

  String _subLabel(LedgerRepository repo, String? subId) {
    if (subId == null) return 'Select account';
    final sub = repo.subAccounts.where((s) => s.id == subId).firstOrNull;
    if (sub == null) return 'Select account';
    final acct = repo.accountById(sub.accountId);
    return '${acct?.name ?? ''} · ${sub.name}';
  }

  Future<void> _pickAccount(LedgerRepository repo, {required bool isDest}) async {
    final items = [
      for (final a in repo.accounts)
        for (final s in repo.subsOf(a.id))
          PickerItem(
            id: s.id,
            label: '${a.name} · ${s.name}',
            meta: a.type.label,
            glyph: a.initial,
            tone: a.colorTone,
          ),
    ];
    final picked = await showPickerSheet(
      context,
      title: isDest ? 'Choose destination' : 'Choose account',
      searchHint: 'Search accounts and sub-accounts',
      items: items,
      selectedId: isDest ? _destSubId : _sourceSubId,
    );
    if (picked != null) {
      setState(() => isDest ? _destSubId = picked : _sourceSubId = picked);
    }
  }

  Future<void> _pickTag(LedgerRepository repo) async {
    final items = [
      for (final t in repo.tags)
        PickerItem(id: t.id, label: t.name, glyph: t.glyph, tone: t.colorTone),
    ];
    final picked = await showPickerSheet(
      context,
      title: 'Choose a tag',
      searchHint: 'Search tags',
      items: items,
      selectedId: _tagId,
      createNoun: 'tag',
      onCreate: (name) => _createTag(name),
    );
    if (picked != null) setState(() => _tagId = picked);
  }

  /// Creates a tag inline from the picker and returns its new id.
  Future<String?> _createTag(String name) async {
    final writer = ref.read(tagWriterProvider);
    if (writer == null || name.trim().isEmpty) return null;
    return writer.create(Tag(id: '', name: name.trim()));
  }

  AccountRef? _ref(LedgerRepository repo, String? subId) {
    if (subId == null) return null;
    final sub = repo.subAccounts.where((s) => s.id == subId).firstOrNull;
    if (sub == null) return null;
    return AccountRef(
      accountId: sub.accountId,
      subAccountId: sub.id,
      label: _subLabel(repo, subId),
    );
  }

  Future<void> _save(LedgerRepository repo) async {
    final writer = ref.read(transactionWriterProvider);
    // Income/refund/adjustment land in the chosen account (destination);
    // expenses leave from it (source); transfers use both.
    final source = _isDestinationKind ? null : _ref(repo, _sourceSubId);
    final dest = _isDestinationKind
        ? _ref(repo, _sourceSubId)
        : (_isTransfer ? _ref(repo, _destSubId) : null);

    if (_isTransfer && source?.subAccountId == dest?.subAccountId) {
      _snack('Transfer needs two different accounts');
      return;
    }

    if (writer == null) {
      _snack("Not signed in — can't save yet.");
      return;
    }

    final title = _titleCtrl.text.trim();
    final description = _descCtrl.text.trim();
    final txn = LedgerTransaction(
      id: _editing?.id ?? 't_${DateTime.now().microsecondsSinceEpoch}',
      kind: _type,
      title: title.isEmpty ? _type.label : title,
      amountMinor: _amountMinor,
      date: _date,
      description: description.isEmpty ? null : description,
      source: source,
      destination: dest,
      tagId: _isTransfer ? null : _tagId,
      recurringRuleId: _editing?.recurringRuleId,
      statementId: _editing?.statementId,
      creationSource: _editing?.creationSource ?? CreationSource.manual,
      createdAt: _editing?.createdAt,
    );

    setState(() => _saving = true);
    try {
      if (_editing != null) {
        await writer.update(_editing!, txn);
      } else {
        await writer.create(txn);
      }
      if (mounted) {
        final verb = _isEditing ? 'updated' : 'saved';
        _snack('${_type.label} $verb · ${MoneyFormatter.magnitude(txn.amount)}');
        widget.onClose?.call();
      }
    } catch (e) {
      if (mounted) {
        setState(() => _saving = false);
        _snack("Couldn't save — nothing was written. Your entry is kept.");
      }
    }
  }

  Future<void> _pickDate() async {
    final now = DateTime.now();
    // Clamp the range around the current date so editing an old (or future)
    // transaction never violates the picker's initialDate bounds.
    var first = DateTime(now.year - 5);
    var last = DateTime(now.year + 1, 12, 31);
    if (_date.isBefore(first)) first = _date;
    if (_date.isAfter(last)) last = _date;
    final picked = await showDatePicker(
      context: context,
      initialDate: _date,
      firstDate: first,
      lastDate: last,
    );
    if (picked != null) {
      setState(() => _date = DateTime(picked.year, picked.month, picked.day));
    }
  }

  String _dateLabel() {
    const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    final now = DateTime.now();
    final isToday = _date.year == now.year && _date.month == now.month && _date.day == now.day;
    final label = '${_date.day} ${months[_date.month - 1]} ${_date.year}';
    return isToday ? 'Today, $label' : label;
  }

  /// Serialises the form fields for dirty-detection against [_baseline].
  String _snapshot() => [
        _type.name,
        _amount,
        _titleCtrl.text,
        _descCtrl.text,
        _sourceSubId ?? '',
        _destSubId ?? '',
        _tagId ?? '',
        _date.toIso8601String(),
      ].join('|');

  Future<void> _handleCancel() async {
    final dirty = _baseline != null && _snapshot() != _baseline;
    if (dirty) {
      final ok = await showLedgerConfirm(
        context,
        title: 'Discard changes?',
        body: _isEditing
            ? 'Your edits to this transaction will be lost.'
            : 'This entry has not been saved and will be lost.',
        confirmLabel: 'Discard',
      );
      if (!ok || !mounted) return;
    }
    widget.onClose?.call();
  }

  void _snack(String msg) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg, style: AppType.sans(13, color: AppColors.textOnInk)),
        backgroundColor: AppColors.inkCard,
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final repo = ref.watch(ledgerRepositoryProvider);
    if (!_seeded) _ensureDefaults(repo);
    _baseline ??= _snapshot();

    final money = Money(_amountMinor);
    final signPrefix = _isIncome ? '+ ' : (_type == TransactionKind.expense ? '− ' : '');
    final amtColor = _isIncome ? AppColors.green : AppColors.textPrimary;

    // Card-spend note: expense whose source sub-account belongs to a card.
    final sourceSub = repo.subAccounts.where((s) => s.id == _sourceSubId).firstOrNull;
    final sourceAcct = sourceSub == null ? null : repo.accountById(sourceSub.accountId);
    final isCardSpend = _type == TransactionKind.expense && (sourceAcct?.isCard ?? false);
    final projectedOutstandingMinor = isCardSpend
        ? repo.accountBalance(sourceAcct!.id).minorUnits.abs() + _amountMinor
        : 0;

    return Scaffold(
      backgroundColor: AppColors.canvas,
      body: SafeArea(
        child: Column(children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(Insets.xl, 0, Insets.xl, 14),
            child: Row(children: [
              GestureDetector(
                onTap: _handleCancel,
                child: Text('Cancel',
                    style: AppType.sans(14, weight: FontWeight.w500, color: AppColors.textSecondary)),
              ),
              Expanded(
                  child: Text(_isEditing ? 'Edit transaction' : 'New transaction',
                      textAlign: TextAlign.center,
                      style: AppType.sans(15, weight: FontWeight.w600))),
              GestureDetector(
                onTap: _canSave ? () => _save(repo) : null,
                child: Container(
                  height: 32,
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: _canSave ? AppColors.green : AppColors.fillStrong,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: _saving
                      ? const SizedBox(
                          width: 15,
                          height: 15,
                          child: CircularProgressIndicator(
                              strokeWidth: 2, color: Color(0xFFEAF3EC)))
                      : Text('Save',
                          style: AppType.sans(13,
                              weight: FontWeight.w600,
                              color: _canSave ? AppColors.textOnInk : AppColors.textQuaternary)),
                ),
              ),
            ]),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: Insets.xl),
            child: Container(
              padding: const EdgeInsets.all(3),
              decoration: BoxDecoration(
                  color: AppColors.fillStrong, borderRadius: BorderRadius.circular(Radii.button)),
              child: Row(children: [
                for (final t in const [
                  TransactionKind.expense,
                  TransactionKind.income,
                  TransactionKind.transfer
                ])
                  Expanded(child: _Segment(t, selected: _type == t, onTap: () => setState(() => _type = t))),
              ]),
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(top: 26),
            child: Column(children: [
              Text(_amtLabel,
                  style: AppType.sans(11,
                      weight: FontWeight.w500, color: AppColors.textTertiary, letterSpacing: 1.1)),
              const SizedBox(height: 8),
              FittedBox(
                child: Text('$signPrefix${MoneyFormatter.magnitude(money)}',
                    style: AppType.serif(52, color: amtColor)),
              ),
              const SizedBox(height: 4),
              Text(_amountMinor > 0 ? 'Tap a key to edit the amount' : 'Enter an amount to continue',
                  style: AppType.sans(11.5, color: AppColors.textTertiary)),
            ]),
          ),
          const SizedBox(height: 20),
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(horizontal: Insets.xl),
              child: Column(children: [
                Container(
                  decoration: BoxDecoration(
                    color: AppColors.surface,
                    borderRadius: BorderRadius.circular(Radii.card),
                    border: Border.all(color: AppColors.hairline),
                  ),
                  child: Column(children: [
                    _TextRow(
                      label: 'Title',
                      controller: _titleCtrl,
                      hint: _isTransfer ? 'To Fixed Deposit' : 'e.g. BigBasket groceries',
                    ),
                    _TextRow(
                      label: 'Note',
                      controller: _descCtrl,
                      hint: 'Add a note (optional)',
                      multiline: true,
                    ),
                    _NavRow(
                      label: _isDestinationKind ? 'To' : 'From',
                      value: _subLabel(repo, _sourceSubId),
                      onTap: () => _pickAccount(repo, isDest: false),
                    ),
                    if (_isTransfer)
                      _NavRow(
                        label: 'To',
                        value: _subLabel(repo, _destSubId),
                        onTap: () => _pickAccount(repo, isDest: true),
                      ),
                    if (!_isTransfer)
                      _TagRow(
                        label: _tagId == null
                            ? 'Uncategorized'
                            : (repo.tagById(_tagId)?.name ?? 'Uncategorized'),
                        onTap: () => _pickTag(repo),
                      ),
                    _NavRow(label: 'Date', value: _dateLabel(), onTap: _pickDate),
                  ]),
                ),
                if (isCardSpend) ...[
                  const SizedBox(height: 9),
                  _CardNote(
                    cardName: sourceAcct!.name,
                    projectedOutstanding: Money(projectedOutstandingMinor),
                  ),
                ],
              ]),
            ),
          ),
          _Keypad(onTap: _tap, onDone: _canSave ? () => _save(repo) : null),
        ]),
      ),
    );
  }

}

/// A labelled free-text row (Title, Note). The controller carries the seeded
/// value so edit/duplicate flows show the existing text.
class _TextRow extends StatelessWidget {
  const _TextRow({
    required this.label,
    required this.controller,
    required this.hint,
    this.multiline = false,
  });
  final String label;
  final TextEditingController controller;
  final String hint;
  final bool multiline;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 5),
      decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: AppColors.hairline))),
      child: Row(children: [
        SizedBox(width: 64, child: Text(label, style: AppType.label.copyWith(fontWeight: FontWeight.w500))),
        Expanded(
          child: TextField(
            controller: controller,
            maxLines: multiline ? 3 : 1,
            minLines: 1,
            style: AppType.sans(13.5, weight: FontWeight.w500),
            cursorColor: AppColors.green,
            decoration: InputDecoration(
              isDense: true,
              border: InputBorder.none,
              hintText: hint,
              hintStyle: AppType.sans(13.5, color: AppColors.textQuaternary),
            ),
          ),
        ),
      ]),
    );
  }
}

class _NavRow extends StatelessWidget {
  const _NavRow({required this.label, required this.value, required this.onTap});
  final String label;
  final String value;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
        decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: AppColors.hairline))),
        child: Row(children: [
          SizedBox(width: 64, child: Text(label, style: AppType.label.copyWith(fontWeight: FontWeight.w500))),
          Expanded(child: Text(value, style: AppType.sans(13.5, weight: FontWeight.w500))),
          const Icon(Icons.chevron_right, size: 18, color: Color(0xFFC6C9BE)),
        ]),
      ),
    );
  }
}

class _TagRow extends StatelessWidget {
  const _TagRow({required this.label, required this.onTap});
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
        decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: AppColors.hairline))),
        child: Row(children: [
          SizedBox(width: 64, child: Text('Tag', style: AppType.label.copyWith(fontWeight: FontWeight.w500))),
          Expanded(
            child: Align(
              alignment: Alignment.centerLeft,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                decoration: BoxDecoration(
                    color: AppColors.greenTintBg, borderRadius: BorderRadius.circular(8)),
                child: Text(label, style: AppType.sans(12, weight: FontWeight.w500, color: AppColors.green)),
              ),
            ),
          ),
          const Icon(Icons.chevron_right, size: 18, color: Color(0xFFC6C9BE)),
        ]),
      ),
    );
  }
}

class _CardNote extends StatelessWidget {
  const _CardNote({required this.cardName, required this.projectedOutstanding});
  final String cardName;

  /// Current card outstanding plus this spend, in card currency.
  final Money projectedOutstanding;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 11),
      decoration: BoxDecoration(
        color: AppColors.amberTintBg,
        borderRadius: BorderRadius.circular(13),
        border: Border.all(color: AppColors.amber.withValues(alpha: .2)),
      ),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Icon(Icons.info_outline, size: 16, color: AppColors.amber),
        const SizedBox(width: 9),
        Expanded(
          child: Text(
            'Card spend — $cardName outstanding becomes ${MoneyFormatter.magnitude(projectedOutstanding)} after this.',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AppType.sans(11.5, height: 1.45, color: AppColors.amberText),
          ),
        ),
      ]),
    );
  }
}

class _Segment extends StatelessWidget {
  const _Segment(this.kind, {required this.selected, required this.onTap});
  final TransactionKind kind;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        height: 34,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: selected ? AppColors.surface : Colors.transparent,
          borderRadius: BorderRadius.circular(9),
          boxShadow: selected
              ? [BoxShadow(color: Colors.black.withValues(alpha: .12), blurRadius: 2, offset: const Offset(0, 1))]
              : null,
        ),
        child: Text(kind.label,
            style: AppType.sans(12.5,
                weight: FontWeight.w600,
                color: selected ? AppColors.textPrimary : AppColors.textSecondary)),
      ),
    );
  }
}

class _Keypad extends StatelessWidget {
  const _Keypad({required this.onTap, this.onDone});
  final void Function(String) onTap;

  /// Invoked by the ✓ key; null disables it (amount not yet valid).
  final VoidCallback? onDone;

  static const _keys = ['1', '2', '3', '⌫', '4', '5', '6', '·', '7', '8', '9', '', '00', '0', '.', '✓'];

  /// Keys forwarded to [onTap]; '·' is an alias for the decimal separator.
  static String _value(String k) => k == '·' ? '.' : k;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(6, 9, 6, 30),
      decoration: const BoxDecoration(
        border: Border(top: BorderSide(color: AppColors.hairline)),
      ).copyWith(color: AppColors.fillStrong),
      child: GridView.count(
        crossAxisCount: 4,
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        crossAxisSpacing: 7,
        mainAxisSpacing: 7,
        childAspectRatio: 2.0,
        children: [for (final k in _keys) _key(k)],
      ),
    );
  }

  Widget _key(String k) {
    if (k.isEmpty) return const SizedBox.shrink();
    final isDone = k == '✓';
    final isBksp = k == '⌫';
    return Material(
      color: isDone
          ? (onDone == null ? AppColors.fillStrong : AppColors.green)
          : isBksp
              ? AppColors.fill
              : AppColors.surface,
      borderRadius: BorderRadius.circular(11),
      child: InkWell(
        borderRadius: BorderRadius.circular(11),
        onTap: isDone ? onDone : () => onTap(_value(k)),
        child: Container(
          height: 46,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(11),
            border: (isDone || isBksp) ? null : Border.all(color: AppColors.hairline),
          ),
          child: Text(k,
              style: AppType.sans(isDone ? 17 : (isBksp ? 16 : 20),
                  weight: isDone ? FontWeight.w600 : FontWeight.w500,
                  color: isDone ? AppColors.textOnInk : (isBksp ? AppColors.neutralFg : AppColors.textPrimary))),
        ),
      ),
    );
  }
}
