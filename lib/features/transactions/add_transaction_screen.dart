import 'package:firebase_core/firebase_core.dart' show FirebaseException;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/money/amount_expression.dart';
import '../../core/money/money.dart';
import '../../core/money/money_formatter.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/app_typography.dart';
import '../../data/analytics.dart';
import '../../data/firestore/firebase_providers.dart';
import '../../data/firestore/shared_providers.dart';
import '../../data/ledger_repository.dart';
import '../../data/providers.dart';
import '../../domain/enums.dart';
import '../../domain/models/account.dart';
import '../../domain/models/ledger_transaction.dart';
import '../../domain/models/tag.dart';
import '../../domain/shared/split_math.dart';
import '../../widgets/amount_input.dart';
import '../../widgets/sheets.dart';
import '../friends/add_shared_expense_screen.dart';

/// Arguments for the Add screen, passed via the router's `extra`.
/// - [edit]: update an existing transaction in place (id preserved).
/// - [template]: prefill the fields but save as a NEW transaction (Duplicate).
/// Both null → a blank new-transaction flow.
class AddTransactionArgs {
  const AddTransactionArgs(
      {this.edit, this.template, this.initialKind, this.suggestedTagName});
  final LedgerTransaction? edit;
  final LedgerTransaction? template;

  /// A category the voice parse proposed because none of the user's tags fit.
  /// Shown on the Tag row as a pending suggestion and created only if the user
  /// saves with it still selected.
  final String? suggestedTagName;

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

  /// Raw amount entry in major units, optionally with one '.' and up to two
  /// decimal digits (paise), e.g. '', '120', '99.5', '99.99' — or a sum of
  /// such operands ('250+150'), see [AmountExpression]. Backed by the system
  /// decimal keyboard plus [AmountOperatorBar]; [AmountInputFormatter]
  /// enforces the shape.
  final TextEditingController _amountCtrl = TextEditingController();
  final FocusNode _amountFocus = FocusNode();
  final TextEditingController _titleCtrl = TextEditingController();
  final TextEditingController _descCtrl = TextEditingController();
  String? _sourceSubId;
  String? _destSubId;
  String? _tagId;

  /// A model-proposed category, pending until Save creates it. Cleared the
  /// moment the user picks a real tag instead.
  String? _suggestedTag;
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

  /// True when this entry would be the user's first transaction — tracked for
  /// the activation funnel (no amounts or text are ever sent).
  bool _first = false;

  @override
  void initState() {
    super.initState();
    final repo = ref.read(ledgerRepositoryProvider);
    if (widget.args?.edit == null && repo.loaded && repo.transactions.isEmpty) {
      _first = true;
      ref.read(analyticsProvider).log('first_transaction_started', {'kind': _type.name});
    }
    // Prefill from an edited or duplicated transaction.
    _suggestedTag = widget.args?.suggestedTagName;
    final seed = widget.args?.edit ?? widget.args?.template;
    if (seed != null) {
      _seeded = true;
      _editing = widget.args?.edit; // only edit mode updates in place
      _type = seed.kind;
      _amountCtrl.text = _amountStringFromMinor(seed.amountMinor);
      _titleCtrl.text = seed.title;
      _descCtrl.text = seed.description ?? '';
      _tagId = seed.tagId;
      _date = seed.date;
      switch (seed.kind) {
        case TransactionKind.income:
        case TransactionKind.refund:
        case TransactionKind.adjustment:
        case TransactionKind.settlement:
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
    // Re-evaluate Save gating and the amount preview as the user types.
    _amountCtrl.addListener(() {
      setState(() {});
      _revalidateIfShowing();
    });
    // Leaving the field settles a sum into its result ('250+150' → '400').
    _amountFocus.addListener(() {
      if (_amountFocus.hasFocus || !AmountExpression.hasOperator(_amountCtrl.text)) return;
      if (_amountMinor > 0) _amountCtrl.text = _amountStringFromMinor(_amountMinor);
    });
  }

  @override
  void dispose() {
    _amountCtrl.dispose();
    _amountFocus.dispose();
    _titleCtrl.dispose();
    _descCtrl.dispose();
    super.dispose();
  }

  /// Renders minor units back into the keypad string, preserving paise
  /// (`12345` → `'123.45'`, `12300` → `'123'`).
  static String _amountStringFromMinor(int minor) {
    if (minor <= 0) return '';
    final rupees = minor ~/ 100;
    final paise = minor % 100;
    if (paise == 0) return rupees.toString();
    return '$rupees.${paise.toString().padLeft(2, '0')}';
  }

  bool get _isTransfer => _type == TransactionKind.transfer;
  bool get _isCredit =>
      _type == TransactionKind.income || _type == TransactionKind.refund;

  /// Kinds whose money lives in `destination` and use the single account
  /// picker (income, refund, adjustment).
  bool get _isDestinationKind =>
      _isCredit || _type == TransactionKind.adjustment;

  /// The entered amount (or the result of an entered sum) in minor units
  /// (paise), without truncation; 0 while empty or malformed.
  int get _amountMinor => AmountExpression.evaluate(_amountCtrl.text) ?? 0;

  // Per-field validation messages, set when Save is pressed and cleared as
  // soon as the field is fixed. Save stays tappable even when the form is
  // incomplete — a dead grey button tells the user nothing about *why*.
  String? _amountError;
  String? _sourceError;
  String? _destError;

  /// Before the user has any account, an expense or income can still be
  /// recorded: it counts in spending/income but moves no balance (net worth
  /// stays unset rather than inventing a ₹0 account).
  bool _accountOptional(LedgerRepository repo) =>
      repo.accounts.isEmpty &&
      (_type == TransactionKind.expense || _type == TransactionKind.income);

  /// Fills the field errors and returns whether the form can be saved.
  bool _validate() {
    final repo = ref.read(ledgerRepositoryProvider);
    final amount = _amountMinor <= 0 ? 'Enter an amount above ${MoneyFormatter.ledgerSymbol}0' : null;
    final source = _sourceSubId == null && !_accountOptional(repo)
        ? (_isDestinationKind ? 'Choose the account it came into' : 'Choose the account it came from')
        : null;
    final dest = !_isTransfer
        ? null
        : _destSubId == null
            ? 'Choose the account to move money into'
            : _destSubId == _sourceSubId
                ? 'Pick a different account than the one above'
                : null;
    setState(() {
      _amountError = amount;
      _sourceError = source;
      _destError = dest;
    });
    return amount == null && source == null && dest == null;
  }

  /// Re-checks only the fields that already show an error, so a message
  /// disappears the moment the user fixes it.
  void _revalidateIfShowing() {
    if (_amountError == null && _sourceError == null && _destError == null) {
      return;
    }
    _validate();
  }

  String get _amtLabel => switch (_type) {
        TransactionKind.income => 'AMOUNT RECEIVED',
        TransactionKind.refund => 'AMOUNT REFUNDED',
        TransactionKind.transfer => 'AMOUNT TO MOVE',
        _ => 'AMOUNT SPENT',
      };

  /// Max digits in the rupee (integer) part of the entry.
  static const int _maxIntDigits = 9;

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
      _revalidateIfShowing();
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
    // Picking (or creating) a tag by hand supersedes the suggestion — without
    // this, saving would still create the proposed category behind their back.
    if (picked != null) {
      setState(() {
        _tagId = picked;
        _suggestedTag = null;
      });
    }
  }

  /// The pending suggestion, or null once it has been superseded by a real tag
  /// or already exists (a tag created meanwhile with the same name wins).
  String? get _pendingSuggestion {
    final name = _suggestedTag?.trim();
    if (name == null || name.isEmpty || _isTransfer) return null;
    return name;
  }

  /// Creates a tag inline from the picker and returns its new id.
  Future<String?> _createTag(String name) async {
    final writer = ref.read(tagWriterProvider);
    if (writer == null || name.trim().isEmpty) return null;
    return writer.create(Tag(id: '', name: name.trim()));
  }

  /// Carries the in-progress expense (amount, title, tag, account, date) into
  /// the shared-expense
  /// split builder. A split is a cross-user shared expense, so it's created
  /// through that screen (which owns the split math + shared writes) rather
  /// than duplicating any of it here.
  Future<void> _splitWithFriend() async {
    final me = ref.read(sharedUserProvider);
    if (me == null) {
      _snack('Sign in with an email to split with friends');
      return;
    }
    final ledger = await ref.read(sharedLedgerProvider.future);
    final conns = ledger.connections;
    if (!mounted) return;
    if (conns.isEmpty) {
      _snack('Add a friend first to split an expense');
      context.push('/friends');
      return;
    }
    var connId = conns.first.id;
    if (conns.length > 1) {
      final picked = await showPickerSheet(
        context,
        title: 'Split with',
        searchHint: 'Search friends',
        items: [
          for (final c in conns)
            PickerItem(id: c.id, label: c.displayName(c.otherUid(me.uid))),
        ],
      );
      if (picked == null || !mounted) return;
      connId = picked;
    }
    final title = _titleCtrl.text.trim();
    final repo = ref.read(ledgerRepositoryProvider);
    context.pushReplacement(
      '/friends/$connId/add-expense',
      extra: SharedExpensePrefill(
        title: title.isEmpty ? null : title,
        amountMinor: _amountMinor > 0 ? _amountMinor : null,
        method: SplitMethod.equal,
        tagId: _tagId,
        suggestedTagName: _pendingSuggestion,
        payFrom: _ref(repo, _sourceSubId),
        date: _date,
        // In edit mode, hand over the original so it's deleted once the split
        // saves (convert-to-split); null for a fresh entry.
        replaces: _editing,
      ),
    );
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

    // Approving the suggestion IS saving with it still on the row: create the
    // category first so the transaction is filed under a real tag. If the tag
    // write fails, save the transaction untagged rather than losing the entry.
    var tagId = _tagId;
    final suggestion = _pendingSuggestion;
    if (tagId == null && suggestion != null) {
      final existing = repo.tags
          .where((t) => t.name.trim().toLowerCase() == suggestion.toLowerCase())
          .firstOrNull;
      tagId = existing?.id ?? await _createTag(suggestion);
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
      tagId: _isTransfer ? null : tagId,
      recurringRuleId: _editing?.recurringRuleId,
      statementId: _editing?.statementId,
      // Preserve shared-expense linkage: the detail screen blocks editing these
      // through this flow, but if a shared entry is ever seeded here, don't
      // silently strip its `sharedExpenses` link or split-share analytics.
      sharedExpenseId: _editing?.sharedExpenseId,
      personalShareMinor: _editing?.personalShareMinor,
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
      if (_first) {
        final created =
            ref.read(authServiceProvider).currentUser?.metadata.creationTime;
        ref.read(analyticsProvider).log('first_transaction_completed', {
          'kind': _type.name,
          'has_account': (source ?? dest) != null ? 1 : 0,
          if (created != null)
            'seconds_since_signup': DateTime.now().difference(created).inSeconds,
        });
      }
      if (mounted) {
        final verb = _isEditing ? 'updated' : 'saved';
        final created = tagId != null && _tagId == null && suggestion != null
            ? ' · new tag $suggestion'
            : '';
        _snack(
            '${_type.label} $verb · ${MoneyFormatter.magnitude(txn.amount)}$created');
        widget.onClose?.call();
      }
    } catch (e) {
      if (_first) {
        ref.read(analyticsProvider).log('first_transaction_failed', {
          'kind': _type.name,
          'error_code': e is FirebaseException ? e.code : e.runtimeType.toString(),
        });
      }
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
        _amountCtrl.text,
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
    final signPrefix = _isCredit ? '+ ' : (_type == TransactionKind.expense ? '− ' : '');
    final amtColor = _isCredit ? AppColors.green : AppColors.textPrimary;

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
                onTap: _saving
                    ? null
                    : () {
                        if (!_validate()) {
                          if (_amountError != null) _amountFocus.requestFocus();
                          _snack('Check the highlighted fields below');
                          return;
                        }
                        _save(repo);
                      },
                child: Container(
                  height: 32,
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: _saving ? AppColors.greenHover : AppColors.green,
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
                              weight: FontWeight.w600, color: AppColors.textOnInk)),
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
                  TransactionKind.transfer,
                  TransactionKind.refund,
                ])
                  Expanded(
                      child: _Segment(t, selected: _type == t, onTap: () {
                    setState(() => _type = t);
                    _revalidateIfShowing();
                  })),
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
              Row(mainAxisSize: MainAxisSize.min, mainAxisAlignment: MainAxisAlignment.center, children: [
                Text('$signPrefix${MoneyFormatter.ledgerSymbol}', style: AppType.serif(52, color: amtColor)),
                Flexible(
                  child: IntrinsicWidth(
                    child: TextField(
                      controller: _amountCtrl,
                      focusNode: _amountFocus,
                      autofocus: !_seeded,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      inputFormatters: [AmountInputFormatter(maxIntDigits: _maxIntDigits)],
                      textInputAction: TextInputAction.done,
                      // Shrink for long sums so they stay on screen.
                      style: AppType.serif(_amountCtrl.text.length > 9 ? 36 : 52, color: amtColor),
                      cursorColor: amtColor,
                      decoration: InputDecoration(
                        isDense: true,
                        border: InputBorder.none,
                        contentPadding: EdgeInsets.zero,
                        hintText: '0',
                        hintStyle: AppType.serif(52, color: AppColors.textTertiary),
                      ),
                    ),
                  ),
                ),
              ]),
              AmountOperatorBar(controller: _amountCtrl, focusNode: _amountFocus),
              const SizedBox(height: 4),
              Text(
                  _amountError ??
                      (_amountMinor > 0
                          ? '${AmountExpression.hasOperator(_amountCtrl.text) ? '= ' : ''}'
                              '${MoneyFormatter.magnitude(money)}'
                          : 'Enter an amount to continue'),
                  style: AppType.sans(11.5,
                      weight: _amountError != null ? FontWeight.w600 : FontWeight.w400,
                      color: _amountError != null
                          ? AppColors.terracottaText
                          : AppColors.textTertiary)),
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
                      value: _sourceSubId == null && _accountOptional(repo)
                          ? 'No account yet · add one'
                          : _subLabel(repo, _sourceSubId),
                      error: _sourceError,
                      // With no accounts the picker would be empty: open the
                      // add-account flow, which returns here when saved.
                      onTap: () => repo.accounts.isEmpty
                          ? context.push('/onboarding')
                          : _pickAccount(repo, isDest: false),
                    ),
                    if (_isTransfer)
                      _NavRow(
                        label: 'To',
                        value: _subLabel(repo, _destSubId),
                        error: _destError,
                        onTap: () => _pickAccount(repo, isDest: true),
                      ),
                    if (!_isTransfer)
                      _TagRow(
                        label: _tagId != null
                            ? (repo.tagById(_tagId)?.name ?? 'Uncategorized')
                            : (_pendingSuggestion ?? 'Uncategorized'),
                        // A suggested category is not a tag yet: mark it, and
                        // say so, so Save is a deliberate approval.
                        suggested: _tagId == null && _pendingSuggestion != null,
                        onTap: () => _pickTag(repo),
                      ),
                    _NavRow(label: 'Date', value: _dateLabel(), onTap: _pickDate),
                    // Split an expense with a friend — carries the entered
                    // amount/title into the shared-expense builder. In edit mode
                    // this converts the existing expense (deleted on split save);
                    // hidden for expenses that are already part of a split.
                    if (_type == TransactionKind.expense &&
                        _editing?.sharedExpenseId == null)
                      _NavRow(
                        label: _isEditing ? 'Convert' : 'Split',
                        value: _isEditing ? 'To a split with a friend' : 'With a friend',
                        onTap: _splitWithFriend,
                      ),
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
  const _NavRow(
      {required this.label,
      required this.value,
      required this.onTap,
      this.error});
  final String label;
  final String value;
  final VoidCallback onTap;

  /// When set, the row is tinted and the message is shown under the value.
  final String? error;

  @override
  Widget build(BuildContext context) {
    final bad = error != null;
    return InkWell(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
        decoration: BoxDecoration(
          color: bad ? AppColors.terracottaTintBg : null,
          border: const Border(bottom: BorderSide(color: AppColors.hairline)),
        ),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          SizedBox(
              width: 64,
              child: Text(label,
                  style: AppType.label.copyWith(
                      fontWeight: FontWeight.w500,
                      color: bad ? AppColors.terracottaText : null))),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(value, style: AppType.sans(13.5, weight: FontWeight.w500)),
              if (bad) ...[
                const SizedBox(height: 3),
                Text(error!,
                    style: AppType.sans(11,
                        weight: FontWeight.w500, color: AppColors.terracottaText)),
              ],
            ]),
          ),
          const Icon(Icons.chevron_right, size: 18, color: Color(0xFFC6C9BE)),
        ]),
      ),
    );
  }
}

class _TagRow extends StatelessWidget {
  const _TagRow({required this.label, required this.onTap, this.suggested = false});
  final String label;
  final VoidCallback onTap;

  /// The label is a category the parse proposed, not an existing tag: it is
  /// shown as a "+ Name" chip with a note, and created on save.
  final bool suggested;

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
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Align(
                  alignment: Alignment.centerLeft,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                    decoration: BoxDecoration(
                        color: suggested ? AppColors.amberTintBg : AppColors.greenTintBg,
                        borderRadius: BorderRadius.circular(8)),
                    child: Text(suggested ? '+ $label' : label,
                        style: AppType.sans(12,
                            weight: FontWeight.w500,
                            color: suggested ? AppColors.amberText : AppColors.green)),
                  ),
                ),
                if (suggested) ...[
                  const SizedBox(height: 3),
                  Text('Suggested category · created when you save',
                      style: AppType.sans(10.5, color: AppColors.textTertiary)),
                ],
              ],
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
