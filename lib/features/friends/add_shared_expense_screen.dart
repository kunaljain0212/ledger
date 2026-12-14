import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/money/amount_expression.dart';
import '../../core/money/money.dart';
import '../../core/money/money_formatter.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/app_typography.dart';
import '../../data/firestore/firebase_providers.dart';
import '../../data/firestore/shared_providers.dart';
import '../../data/firestore/shared_writer.dart';
import '../../data/ledger_repository.dart';
import '../../data/providers.dart';
import '../../domain/models/ledger_transaction.dart';
import '../../domain/models/tag.dart';
import '../../domain/shared/shared_models.dart';
import '../../domain/shared/split_math.dart';
import '../../widgets/amount_input.dart';
import '../../widgets/common.dart';
import '../../widgets/sheets.dart';
import 'friends_ui.dart';

/// Split builder (PRD screens 10–11): one screen, segmented method control,
/// rows recalc live, a persistent validator footer, and a visible rounding
/// note. Payer (creator) is the current user; the remainder is assigned to
/// their share (ROUND-RULE). R2 UI covers 1 friend; the math is N-safe.
/// Optional prefill for the split builder (from voice or a "convert to split"
/// action). Fills title/amount/method — the payer still picks the account and
/// reviews before saving. When [replaces] is set, that personal transaction is
/// deleted only after the split saves successfully (convert-to-split), so a
/// cancel never loses the original.
class SharedExpensePrefill {
  const SharedExpensePrefill({
    this.title,
    this.amountMinor,
    this.method,
    this.payFrom,
    this.tagId,
    this.suggestedTagName,
    this.payerShareMinor,
    this.friendShareMinor,
    this.payerWeight,
    this.friendWeight,
    this.replaces,
    this.editing,
    this.date,
  }) : assert(replaces == null || editing == null);
  final String? title;
  final int? amountMinor;
  final SplitMethod? method;
  final AccountRef? payFrom;
  final String? tagId;

  /// A category the voice parse proposed because none of the user's tags fit;
  /// created only if the user saves with it still on the Tag row.
  final String? suggestedTagName;

  /// Exact-split shares in paise (for [SplitMethod.exact]).
  final int? payerShareMinor;
  final int? friendShareMinor;

  /// Ratio-split whole-number parts (for [SplitMethod.ratio]).
  final int? payerWeight;
  final int? friendWeight;

  final LedgerTransaction? replaces;
  final SharedExpense? editing;

  /// Expense date carried over from the Add screen (defaults to today).
  final DateTime? date;
}

/// Pure edit-state hydration kept separate from the widget lifecycle so split
/// weights/exact amounts can be round-trip tested without Firestore or UI.
typedef SharedExpenseHydration = ({
  bool payerIncluded,
  int payerWeight,
  int friendWeight,
  int payerExactMinor,
  int friendExactMinor,
});

SharedExpenseHydration hydrateSharedExpense(
  SharedExpense expense,
  String payerUid,
) {
  final payer = expense.shareFor(payerUid);
  ParticipantShare? friend;
  for (final share in expense.shares) {
    if (share.uid != payerUid) {
      friend = share;
      break;
    }
  }
  return (
    payerIncluded: payer != null,
    payerWeight: payer?.weight ?? 1,
    friendWeight: friend?.weight ?? 1,
    payerExactMinor: payer?.amountMinor ?? 0,
    friendExactMinor: friend?.amountMinor ?? 0,
  );
}

class AddSharedExpenseScreen extends ConsumerStatefulWidget {
  const AddSharedExpenseScreen({
    super.key,
    required this.connectionId,
    this.prefill,
  });
  final String connectionId;
  final SharedExpensePrefill? prefill;

  @override
  ConsumerState<AddSharedExpenseScreen> createState() => _State();
}

class _State extends ConsumerState<AddSharedExpenseScreen> {
  final _title = TextEditingController();
  final _amount = TextEditingController();
  final _amountFocus = FocusNode();
  final _exactMe = TextEditingController();
  final _exactFriend = TextEditingController();
  SplitMethod _method = SplitMethod.equal;
  int _weightMe = 1;
  int _weightFriend = 1;
  bool _payerIncluded = true;
  AccountRef? _account;
  String? _tagId;

  /// Model-proposed category, pending until Save creates it.
  String? _suggestedTag;
  DateTime _date = DateTime.now();
  bool _saving = false;
  bool _editingHydrated = false;
  bool _accountHydrationStarted = false;

  @override
  void initState() {
    super.initState();
    _amount.addListener(() => setState(() {}));
    // Leaving the field settles a sum into its result ('250+150' → '400').
    _amountFocus.addListener(() {
      if (_amountFocus.hasFocus || !AmountExpression.hasOperator(_amount.text)) return;
      if (_totalMinor > 0) _amount.text = _majorText(_totalMinor);
    });
    final p = widget.prefill;
    if (p != null) {
      if (p.title != null && p.title!.isNotEmpty) _title.text = p.title!;
      if (p.amountMinor != null && p.amountMinor! > 0) {
        final r = p.amountMinor! ~/ 100, paise = p.amountMinor! % 100;
        _amount.text = paise == 0
            ? '$r'
            : '$r.${paise.toString().padLeft(2, '0')}';
      }
      if (p.method != null) _method = p.method!;
      if (p.payFrom != null) _account = p.payFrom;
      _tagId = p.tagId ?? p.replaces?.tagId;
      _suggestedTag = p.suggestedTagName;
      if (p.date != null) _date = p.date!;
      // Exact/ratio splits: prefill the per-person amounts / weights so a
      // spoken "I paid 600, Ketan 400" or "split 2:1" lands ready to save.
      if (p.payerShareMinor != null) _exactMe.text = _majorText(p.payerShareMinor!);
      if (p.friendShareMinor != null) {
        _exactFriend.text = _majorText(p.friendShareMinor!);
      }
      if (p.payerWeight != null && p.payerWeight! > 0) _weightMe = p.payerWeight!;
      if (p.friendWeight != null && p.friendWeight! > 0) {
        _weightFriend = p.friendWeight!;
      }
      final editing = p.editing;
      if (editing != null) {
        _title.text = editing.title;
        _amount.text = _majorText(editing.totalMinor);
        _method = editing.splitMethod;
        _date = editing.date;
      }
    }
  }

  @override
  void dispose() {
    for (final c in [_title, _amount, _exactMe, _exactFriend]) {
      c.dispose();
    }
    _amountFocus.dispose();
    super.dispose();
  }

  /// The entered total (or the result of an entered sum) in minor units.
  int get _totalMinor => AmountExpression.evaluate(_amount.text) ?? 0;

  int _exact(TextEditingController c) {
    final v = double.tryParse(c.text.trim());
    return v == null ? 0 : Money.fromMajor(v).minorUnits;
  }

  static String _majorText(int minor) {
    final major = minor ~/ 100;
    final fraction = minor.abs() % 100;
    return fraction == 0
        ? '$major'
        : '$major.${fraction.toString().padLeft(2, '0')}';
  }

  void _hydrateEditing(SharedUser me, LedgerRepository repo) {
    final editing = widget.prefill?.editing;
    if (editing == null) return;
    if (!_editingHydrated) {
      _editingHydrated = true;
      final hydrated = hydrateSharedExpense(editing, me.uid);
      _payerIncluded = hydrated.payerIncluded;
      _weightMe = hydrated.payerWeight;
      _weightFriend = hydrated.friendWeight;
      _exactMe.text = _majorText(hydrated.payerExactMinor);
      _exactFriend.text = _majorText(hydrated.friendExactMinor);
    }
    if (_accountHydrationStarted) return;
    _accountHydrationStarted = true;
    final ledgerId = 't_se_${editing.id}';
    final local = repo.transactions
        .where((t) => t.id == ledgerId && !t.deleted)
        .firstOrNull;
    if (local?.source != null) {
      _account = local!.source;
      _tagId = local.tagId;
      return;
    }
    _loadEditingLedgerMetadata(ledgerId);
  }

  Future<void> _loadEditingLedgerMetadata(String ledgerId) async {
    try {
      final refs = ref.read(firestoreRefsProvider);
      if (refs == null) return;
      final snap = await refs.transactions.doc(ledgerId).get();
      final data = snap.data();
      if (data == null || data['deleted'] == true) return;
      final stored = LedgerTransaction.fromMap(ledgerId, data);
      if (mounted) {
        setState(() {
          _account = stored.source;
          _tagId = stored.tagId;
        });
      }
    } catch (_) {
      // The stored account is authoritative, but an unavailable entry should
      // not block the screen: leaving this null forces the payer to re-pick.
    }
  }

  @override
  Widget build(BuildContext context) {
    final me = ref.watch(sharedUserProvider);
    final ledger = ref.watch(sharedLedgerProvider).valueOrNull;
    final repo = ref.watch(ledgerRepositoryProvider);
    final conn = ledger?.connections
        .where((c) => c.id == widget.connectionId)
        .firstOrNull;

    if (me == null || conn == null) {
      return Scaffold(
        backgroundColor: AppColors.canvas,
        body: const Center(
          child: CircularProgressIndicator(color: AppColors.green),
        ),
      );
    }
    _hydrateEditing(me, repo);
    final friendUid = conn.otherUid(me.uid);
    final friendName = conn.displayName(friendUid);

    final participants = _participants(me.uid, friendUid);
    final result = computeShares(
      totalMinor: _totalMinor,
      method: _method,
      participants: participants,
      payerId: me.uid,
    );
    final remaining = remainingFor(_totalMinor, participants);
    final valid = _isValid(result, me.uid, remaining);

    return Scaffold(
      backgroundColor: AppColors.canvas,
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            _header(context, valid, () => _save(conn, me, friendUid, result)),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(Insets.xl, 8, Insets.xl, 40),
                children: [
                  _amountField(),
                  const SizedBox(height: Insets.lg),
                  _detailsCard(context, repo, friendName),
                  const SizedBox(height: Insets.lg),
                  _methodControl(),
                  const SizedBox(height: Insets.md),
                  _splitCard(me, friendUid, friendName, result),
                ],
              ),
            ),
            _validatorFooter(result, me.uid, remaining, valid),
          ],
        ),
      ),
    );
  }

  List<SplitParticipant> _participants(String meUid, String friendUid) {
    final rows = <SplitParticipant>[];
    if (_payerIncluded) {
      rows.add(
        SplitParticipant(
          meUid,
          weight: _weightMe,
          exactMinor: _exact(_exactMe),
        ),
      );
    }
    rows.add(
      SplitParticipant(
        friendUid,
        weight: _weightFriend,
        exactMinor: _exact(_exactFriend),
      ),
    );
    return rows;
  }

  bool _isValid(SplitResult r, String meUid, int remaining) {
    if (_totalMinor <= 0) return false;
    if (_account == null) return false;
    if (_method == SplitMethod.exact && remaining != 0) return false;
    if (zeroNonPayerShares(r, meUid).isNotEmpty) return false;
    return true;
  }

  Widget _header(BuildContext context, bool valid, VoidCallback onSave) =>
      Padding(
        padding: const EdgeInsets.fromLTRB(Insets.xl, 8, Insets.xl, 12),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            GestureDetector(
              onTap: () => context.pop(),
              child: Text(
                'Cancel',
                style: AppType.sans(14, color: AppColors.textSecondary),
              ),
            ),
            Text(
              widget.prefill?.editing == null
                  ? 'Split with friend'
                  : 'Edit split',
              style: AppType.sans(15, weight: FontWeight.w600),
            ),
            if (_saving)
              const SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: AppColors.green,
                ),
              )
            else
              GestureDetector(
                onTap: valid ? onSave : null,
                child: Text(
                  'Save',
                  style: AppType.sans(
                    14,
                    weight: FontWeight.w600,
                    color: valid ? AppColors.green : AppColors.textQuaternary,
                  ),
                ),
              ),
          ],
        ),
      );

  Widget _amountField() => Column(
    children: [
      Text(
        'TOTAL AMOUNT',
        style: AppType.sans(
          11,
          color: AppColors.textTertiary,
          letterSpacing: 1.2,
        ),
      ),
      const SizedBox(height: 6),
      TextField(
        controller: _amount,
        focusNode: _amountFocus,
        autofocus: true,
        textAlign: TextAlign.center,
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        inputFormatters: [AmountInputFormatter()],
        style: AppType.serif(44),
        decoration: InputDecoration(
          border: InputBorder.none,
          hintText: '${MoneyFormatter.ledgerSymbol}0',
          hintStyle: AppType.serif(44, color: AppColors.textQuaternary),
          isCollapsed: true,
        ),
      ),
      if (AmountExpression.hasOperator(_amount.text) && _totalMinor > 0)
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Text('= ${MoneyFormatter.magnitude(Money(_totalMinor))}',
              style: AppType.sans(12, color: AppColors.textTertiary)),
        ),
      AmountOperatorBar(controller: _amount, focusNode: _amountFocus),
    ],
  );

  Widget _detailsCard(BuildContext context, repo, String friendName) =>
      SurfaceCard(
        clip: true,
        padding: EdgeInsets.zero,
        child: Column(
          children: [
            _fieldRow(
              'Title',
              child: TextField(
                controller: _title,
                style: AppType.sans(13.5, weight: FontWeight.w500),
                decoration: const InputDecoration(
                  border: InputBorder.none,
                  isCollapsed: true,
                  hintText: 'Dinner, cab, rent…',
                ),
              ),
            ),
            _tapRow(
              'Pay from',
              _account?.label ?? 'Choose account',
              onTap: () async {
                final a = await pickAccount(context, repo);
                if (a != null) setState(() => _account = a);
              },
            ),
            _tapRow('Date', _dateLabel(), onTap: _pickDate),
            _tapRow(
              'Tag',
              _tagId != null
                  ? (repo.tagById(_tagId)?.name ?? 'Uncategorized')
                  : (_suggestedTag == null
                      ? 'Uncategorized'
                      : '+ $_suggestedTag · created on save'),
              onTap: () => _pickTag(repo),
            ),
            _tapRow('With', friendName, muted: true),
          ],
        ),
      );

  Widget _fieldRow(String label, {required Widget child}) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
    decoration: const BoxDecoration(
      border: Border(bottom: BorderSide(color: AppColors.hairline)),
    ),
    child: Row(
      children: [
        SizedBox(
          width: 64,
          child: Text(
            label,
            style: AppType.sans(12, color: AppColors.textTertiary),
          ),
        ),
        Expanded(child: child),
      ],
    ),
  );

  Widget _tapRow(
    String label,
    String value, {
    VoidCallback? onTap,
    bool muted = false,
  }) => InkWell(
    onTap: onTap,
    child: Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
      decoration: const BoxDecoration(
        border: Border(bottom: BorderSide(color: AppColors.hairline)),
      ),
      child: Row(
        children: [
          SizedBox(
            width: 64,
            child: Text(
              label,
              style: AppType.sans(12, color: AppColors.textTertiary),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: AppType.sans(
                13.5,
                weight: FontWeight.w500,
                color: muted ? AppColors.textSecondary : AppColors.textPrimary,
              ),
            ),
          ),
          if (onTap != null)
            const Text(
              '›',
              style: TextStyle(fontSize: 16, color: Color(0xFFC6C9BE)),
            ),
        ],
      ),
    ),
  );

  Widget _methodControl() => Container(
    padding: const EdgeInsets.all(3),
    decoration: BoxDecoration(
      color: AppColors.fillStrong,
      borderRadius: BorderRadius.circular(Radii.button),
    ),
    child: Row(
      children: [
        for (final m in SplitMethod.values)
          Expanded(
            child: GestureDetector(
              onTap: () => setState(() => _method = m),
              child: Container(
                height: 34,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: _method == m ? AppColors.surface : Colors.transparent,
                  borderRadius: BorderRadius.circular(9),
                ),
                child: Text(
                  m.label,
                  style: AppType.sans(
                    13,
                    weight: FontWeight.w500,
                    color: _method == m
                        ? AppColors.textPrimary
                        : AppColors.textSecondary,
                  ),
                ),
              ),
            ),
          ),
      ],
    ),
  );

  Widget _splitCard(
    SharedUser me,
    String friendUid,
    String friendName,
    SplitResult result,
  ) {
    return SurfaceCard(
      padding: const EdgeInsets.all(4),
      child: Column(
        children: [
          _splitRow(
            'You',
            me.uid,
            result,
            _exactMe,
            () => _weightMe,
            (v) => setState(() => _weightMe = v),
            included: _payerIncluded,
          ),
          const Divider(height: 1, color: AppColors.hairline),
          _splitRow(
            friendName,
            friendUid,
            result,
            _exactFriend,
            () => _weightFriend,
            (v) => setState(() => _weightFriend = v),
            included: true,
          ),
          const Divider(height: 1, color: AppColors.hairline),
          SwitchListTile(
            value: !_payerIncluded,
            activeThumbColor: AppColors.green,
            contentPadding: const EdgeInsets.symmetric(horizontal: 12),
            title: Text(
              "I'm not part of this",
              style: AppType.sans(13, color: AppColors.textSecondary),
            ),
            onChanged: (v) => setState(() => _payerIncluded = !v),
          ),
        ],
      ),
    );
  }

  Widget _splitRow(
    String name,
    String uid,
    SplitResult result,
    TextEditingController exactCtrl,
    int Function() weight,
    ValueChanged<int> setWeight, {
    required bool included,
  }) {
    final share = included ? (result.shares[uid] ?? 0) : 0;
    final money = Money(share);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
      child: Row(
        children: [
          FriendAvatar(name, size: 32),
          const SizedBox(width: 10),
          Expanded(child: Text(name, style: AppType.rowTitle)),
          if (!included)
            Text(
              'Not included',
              style: AppType.sans(12, color: AppColors.textQuaternary),
            )
          else if (_method == SplitMethod.exact)
            SizedBox(
              width: 110,
              child: TextField(
                controller: exactCtrl,
                onChanged: (_) => setState(() {}),
                textAlign: TextAlign.right,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                inputFormatters: [
                  FilteringTextInputFormatter.allow(RegExp(r'[0-9.]')),
                ],
                style: AppType.sans(14, weight: FontWeight.w600, numeric: true),
                decoration: InputDecoration(
                  isDense: true,
                  prefixText: MoneyFormatter.ledgerSymbol,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(9),
                    borderSide: const BorderSide(color: AppColors.hairline),
                  ),
                ),
              ),
            )
          else if (_method == SplitMethod.ratio)
            Row(
              children: [
                _stepBtn('−', () => setWeight((weight() - 1).clamp(1, 999))),
                SizedBox(
                  width: 34,
                  child: Text(
                    '${weight()}',
                    textAlign: TextAlign.center,
                    style: AppType.sans(
                      14,
                      weight: FontWeight.w600,
                      numeric: true,
                    ),
                  ),
                ),
                _stepBtn('+', () => setWeight((weight() + 1).clamp(1, 999))),
                const SizedBox(width: 12),
                SizedBox(
                  width: 80,
                  child: Text(
                    MoneyFormatter.magnitude(money),
                    textAlign: TextAlign.right,
                    style: AppType.sans(
                      14,
                      weight: FontWeight.w600,
                      numeric: true,
                    ),
                  ),
                ),
              ],
            )
          else
            Text(
              MoneyFormatter.magnitude(money),
              style: AppType.sans(15, weight: FontWeight.w600, numeric: true),
            ),
        ],
      ),
    );
  }

  Widget _stepBtn(String glyph, VoidCallback onTap) => GestureDetector(
    onTap: onTap,
    child: Container(
      width: 28,
      height: 28,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: AppColors.fill,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(glyph, style: AppType.sans(16, weight: FontWeight.w600)),
    ),
  );

  Widget _validatorFooter(
    SplitResult result,
    String meUid,
    int remaining,
    bool valid,
  ) {
    String msg;
    Color color;
    if (_totalMinor <= 0) {
      msg = 'Enter an amount';
      color = AppColors.textSecondary;
    } else if (_account == null) {
      // Named explicitly: without it Save is inert and nothing says why.
      msg = 'Choose the account you paid from';
      color = AppColors.amber;
    } else if (zeroNonPayerShares(result, meUid).isNotEmpty) {
      msg = 'Everyone in the split needs a share above ${MoneyFormatter.ledgerSymbol}0';
      color = AppColors.amber;
    } else if (_method == SplitMethod.exact && remaining != 0) {
      final r = Money(remaining.abs());
      msg = remaining > 0
          ? '${MoneyFormatter.magnitude(r)} left to assign'
          : '${MoneyFormatter.magnitude(r)} over';
      color = AppColors.amber;
    } else if (result.remainderMinor != 0) {
      final r = Money(result.remainderMinor.abs());
      final who = result.remainderUid == meUid ? 'your' : "the first person's";
      msg = 'Rounding: +${MoneyFormatter.magnitude(r)} added to $who share';
      color = AppColors.textSecondary;
    } else {
      msg = 'Splits evenly';
      color = AppColors.textSecondary;
    }
    return Container(
      padding: EdgeInsets.fromLTRB(
        Insets.xl,
        12,
        Insets.xl,
        12 + MediaQuery.of(context).padding.bottom,
      ),
      decoration: BoxDecoration(
        color: AppColors.surface,
        border: const Border(top: BorderSide(color: AppColors.hairline)),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(msg, style: AppType.sans(12.5, color: color)),
          ),
        ],
      ),
    );
  }

  String _dateLabel() {
    const mon = [
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'May',
      'Jun',
      'Jul',
      'Aug',
      'Sep',
      'Oct',
      'Nov',
      'Dec',
    ];
    final today = DateTime.now();
    final isToday =
        _date.year == today.year &&
        _date.month == today.month &&
        _date.day == today.day;
    return '${isToday ? 'Today, ' : ''}${_date.day} ${mon[_date.month - 1]} ${_date.year}';
  }

  Future<void> _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _date,
      firstDate: DateTime(2020),
      lastDate: DateTime.now(),
    );
    if (picked != null) setState(() => _date = picked);
  }

  Future<void> _pickTag(LedgerRepository repo) async {
    final picked = await showPickerSheet(
      context,
      title: 'Choose a tag',
      searchHint: 'Search tags',
      items: [
        const PickerItem(id: '', label: 'Uncategorized', glyph: '—'),
        for (final tag in repo.tags)
          PickerItem(
            id: tag.id,
            label: tag.name,
            glyph: tag.glyph,
            tone: tag.colorTone,
          ),
      ],
      selectedId: _tagId ?? '',
      createNoun: 'tag',
      onCreate: _createTag,
    );
    // A hand-picked tag supersedes the suggestion, so saving can't create a
    // category the user just declined.
    if (picked != null && mounted) {
      setState(() {
        _tagId = picked.isEmpty ? null : picked;
        _suggestedTag = null;
      });
    }
  }

  Future<String?> _createTag(String name) async {
    final writer = ref.read(tagWriterProvider);
    if (writer == null || name.trim().isEmpty) return null;
    return writer.create(Tag(id: '', name: name.trim()));
  }

  Future<void> _save(
    Connection conn,
    SharedUser me,
    String friendUid,
    SplitResult result,
  ) async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      // Saving with the suggestion still shown is the approval to create it.
      var tagId = _tagId;
      final suggestion = _suggestedTag?.trim();
      if (tagId == null && suggestion != null && suggestion.isNotEmpty) {
        final repo = ref.read(ledgerRepositoryProvider);
        final existing = repo.tags
            .where((t) => t.name.trim().toLowerCase() == suggestion.toLowerCase())
            .firstOrNull;
        tagId = existing?.id ?? await _createTag(suggestion);
      }
      final shares = [
        for (final e in result.shares.entries)
          ParticipantShare(
            uid: e.key,
            amountMinor: e.value,
            weight: e.key == me.uid ? _weightMe : _weightFriend,
            // Editing may change the math, but a participant's dispute remains
            // their decision. New/previously absent participants are confirmed.
            state:
                widget.prefill?.editing?.shareFor(e.key)?.state ??
                ShareState.confirmed,
            disputeNote: widget.prefill?.editing?.shareFor(e.key)?.disputeNote,
          ),
      ];
      final title = _title.text.trim().isEmpty
          ? 'Shared expense'
          : _title.text.trim();
      final editing = widget.prefill?.editing;
      if (editing != null) {
        await ref
            .read(sharedWriterProvider)!
            .updateSharedExpense(
              existing: editing,
              title: title,
              totalMinor: _totalMinor,
              date: _date,
              method: _method,
              shares: shares,
              payerAccount: _account!,
              tagId: tagId,
            );
      } else {
        await ref
            .read(sharedWriterProvider)!
            .createSharedExpense(
              connection: conn,
              title: title,
              currency: Money.ledgerCurrency,
              totalMinor: _totalMinor,
              date: _date,
              method: _method,
              shares: shares,
              payerAccount: _account!,
              tagId: tagId,
            );
      }
      // Convert-to-split: remove the original personal expense only now that
      // the shared expense is safely written (create-then-delete, so a failure
      // leaves a recoverable duplicate rather than losing the expense).
      final replaces = editing == null ? widget.prefill?.replaces : null;
      if (replaces != null) {
        await ref.read(transactionWriterProvider)?.delete(replaces);
      }
      // Wait for the refetch so the screen we return to already shows this
      // expense, instead of it appearing seconds later.
      await refreshSharedLedger(ref);
      if (mounted) context.pop();
    } catch (e) {
      if (mounted) setState(() => _saving = false);
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Could not save: $e')));
      }
    }
  }
}
