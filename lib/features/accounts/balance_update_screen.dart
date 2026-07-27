import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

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
import '../../widgets/common.dart';
import '../../widgets/sheets.dart';

const _monthNames = [
  'January', 'February', 'March', 'April', 'May', 'June',
  'July', 'August', 'September', 'October', 'November', 'December',
];
const _monthAbbr = [
  'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
  'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
];

/// Update balance & reconcile. Correcting a manual balance offers two explicit
/// treatments — never a silent default: a **correction** (excluded from
/// analytics) or a **real transaction** (included). Each option states its
/// analytical effect with the actual resulting numbers, and every adjustment is
/// appended to an audit history.
///
/// When pushed without a sub-account (Home's Update quick action), a picker
/// over all active non-card sub-accounts opens first; dismissing it pops back —
/// there is no fixture fallback.
class BalanceUpdateScreen extends ConsumerStatefulWidget {
  const BalanceUpdateScreen({super.key, this.subAccountId});
  final String? subAccountId;

  @override
  ConsumerState<BalanceUpdateScreen> createState() => _BalanceUpdateScreenState();
}

class _BalanceUpdateScreenState extends ConsumerState<BalanceUpdateScreen> {
  /// 0 = correction, 1 = record as a real transaction.
  int _treatment = 0;
  String? _subId;
  DateTime _date = _today();
  final _actualController = TextEditingController();
  final _noteController = TextEditingController();
  bool _saving = false;
  bool _pickerOpen = false;

  static DateTime _today() {
    final now = DateTime.now();
    return DateTime(now.year, now.month, now.day);
  }

  @override
  void initState() {
    super.initState();
    final repo = ref.read(ledgerRepositoryProvider);
    final sub = repo.subById(widget.subAccountId);
    if (sub != null && !sub.archived) {
      _subId = sub.id;
      _seedFrom(sub);
    } else {
      // No (valid) sub-account supplied — never fall back to fixtures; ask.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _pickSubAccount(popOnDismiss: true);
      });
    }
    _actualController.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _actualController.dispose();
    _noteController.dispose();
    super.dispose();
  }

  void _seedFrom(SubAccount sub) {
    final minor = sub.currentBalanceMinor;
    _actualController.text =
        minor % 100 == 0 ? '${minor ~/ 100}' : (minor / 100).toString();
  }

  Future<void> _pickSubAccount({required bool popOnDismiss}) async {
    if (_pickerOpen) return;
    _pickerOpen = true;
    final repo = ref.read(ledgerRepositoryProvider);
    final items = <PickerItem>[];
    for (final s in repo.subAccounts) {
      if (s.archived) continue;
      final a = repo.accountById(s.accountId);
      if (a == null || a.archived || a.isCard) continue;
      items.add(PickerItem(
        id: s.id,
        label: '${a.name} · ${s.name}',
        meta: MoneyFormatter.magnitude(s.balance),
        glyph: a.initial,
        tone: a.colorTone,
      ));
    }
    final id = await showPickerSheet(
      context,
      title: 'Choose an account',
      searchHint: 'Search accounts',
      items: items,
      selectedId: _subId,
    );
    _pickerOpen = false;
    if (!mounted) return;
    if (id == null) {
      // Dismissed without choosing: nothing to update, go back.
      if (popOnDismiss && _subId == null) Navigator.of(context).maybePop();
      return;
    }
    final sub = repo.subById(id);
    if (sub == null) return;
    setState(() {
      _subId = id;
      _seedFrom(sub);
    });
  }

  num? get _enteredMajor =>
      num.tryParse(_actualController.text.trim().replaceAll(',', ''));

  void _snack(String msg) {
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(msg)));
  }

  Future<void> _pickDate() async {
    final today = _today();
    final picked = await showDatePicker(
      context: context,
      initialDate: _date,
      firstDate: DateTime(today.year - 5),
      lastDate: today, // a balance can't be reconciled to a future date
    );
    if (picked != null) {
      setState(() => _date = DateTime(picked.year, picked.month, picked.day));
    }
  }

  String _dateLabel() {
    final today = _today();
    final label = '${_date.day} ${_monthAbbr[_date.month - 1]}'
        '${_date.year == today.year ? '' : ' ${_date.year}'}';
    return _date == today ? 'Today, $label' : label;
  }

  Future<void> _save(SubAccount sub, Account? account, Money actual) async {
    final writer = ref.read(transactionWriterProvider);
    if (writer == null) {
      _snack("Not signed in — can't save yet.");
      return;
    }
    final note = _noteController.text.trim();
    setState(() => _saving = true);
    try {
      await writer.reconcile(
        subAccount: AccountRef(
          accountId: sub.accountId,
          subAccountId: sub.id,
          label: account == null ? sub.name : '${account.name} · ${sub.name}',
        ),
        actualMinor: actual.minorUnits,
        asCorrection: _treatment == 0,
        effectiveDate: _date,
        note: note.isEmpty ? null : note,
      );
      if (mounted) {
        _snack('Balance updated · ${MoneyFormatter.magnitude(actual)}');
        Navigator.of(context).maybePop();
      }
    } catch (_) {
      if (mounted) {
        setState(() => _saving = false);
        _snack("Couldn't save — nothing changed.");
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final repo = ref.watch(ledgerRepositoryProvider);
    final SubAccount? sub = repo.subById(_subId);
    final account = sub == null ? null : repo.accountById(sub.accountId);

    return Scaffold(
      backgroundColor: AppColors.canvas,
      body: SafeArea(
        child: sub == null
            ? _buildChooser(context)
            : _buildEditor(context, repo, sub, account),
      ),
    );
  }

  Widget _header({VoidCallback? onSave, bool enabled = false}) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(Insets.xl, 0, Insets.xl, 14),
      child: Row(children: [
        GestureDetector(
          onTap: () => Navigator.of(context).maybePop(),
          child: Text('Cancel',
              style: AppType.sans(14, weight: FontWeight.w500, color: AppColors.textSecondary)),
        ),
        Expanded(
            child: Text('Update balance',
                textAlign: TextAlign.center,
                style: AppType.sans(15, weight: FontWeight.w600))),
        GestureDetector(
          onTap: enabled && !_saving ? onSave : null,
          child: Container(
            height: 32,
            padding: const EdgeInsets.symmetric(horizontal: 14),
            alignment: Alignment.center,
            decoration: BoxDecoration(
                color: enabled ? AppColors.green : AppColors.fillStrong,
                borderRadius: BorderRadius.circular(10)),
            child: _saving
                ? const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 2, color: Color(0xFFEAF3EC)))
                : Text('Save',
                    style: AppType.sans(13,
                        weight: FontWeight.w600,
                        color: enabled ? const Color(0xFFEAF3EC) : AppColors.textTertiary)),
          ),
        ),
      ]),
    );
  }

  /// Shown while no sub-account is chosen yet (picker opens on first frame).
  Widget _buildChooser(BuildContext context) {
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _header(),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: Insets.xl),
        child: GestureDetector(
          onTap: () => _pickSubAccount(popOnDismiss: true),
          child: SurfaceCard(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
            child: Row(children: [
              Expanded(
                  child: Text('Choose an account to update',
                      style: AppType.sans(13.5, weight: FontWeight.w500))),
              const Text('›',
                  style: TextStyle(fontSize: 17, height: 1, color: AppColors.textTertiary)),
            ]),
          ),
        ),
      ),
    ]);
  }

  Widget _buildEditor(
      BuildContext context, LedgerRepository repo, SubAccount sub, Account? account) {
    final summary = ref.watch(summaryProvider);
    final recorded = sub.balance;
    final entered = _enteredMajor;
    final actual = entered == null
        ? recorded
        : Money.fromMajor(entered, currency: recorded.currency);
    final diff = Money(actual.minorUnits - recorded.minorUnits, currency: recorded.currency);
    final canSave = entered != null && !diff.isZero;
    final label = account == null ? sub.name : '${account.name} · ${sub.name}';

    // Real past corrections for this sub-account, newest first, capped.
    final history = repo.transactions
        .where((t) =>
            t.kind == TransactionKind.adjustment &&
            (t.source?.subAccountId == sub.id || t.destination?.subAccountId == sub.id))
        .take(5)
        .toList();

    final monthName = _monthNames[currentMonth.month - 1];
    // Projections only when currencies line up (totals are single-currency).
    final projectable = sub.currency == summary.monthSpending.currency;

    final correctionBody = StringBuffer(
        'Sets the stored balance to ${MoneyFormatter.magnitude(actual)}. '
        'Excluded from income and spending');
    if (projectable) {
      correctionBody.write(
          ' — $monthName spending stays ${MoneyFormatter.magnitude(summary.monthSpending)}.');
    } else {
      correctionBody.write('.');
    }

    final String txnTitle;
    final String txnBody;
    if (diff.isNegative) {
      txnTitle = 'Record as an expense';
      final projected = Money(
          summary.monthSpending.minorUnits + diff.abs.minorUnits,
          currency: summary.monthSpending.currency);
      txnBody = 'Creates a ${MoneyFormatter.magnitude(diff.abs)} expense that appears '
          'in Statistics${projectable ? ' — $monthName spending becomes ${MoneyFormatter.magnitude(projected)}' : ''}.';
    } else if (diff.isPositive) {
      txnTitle = 'Record as income';
      final projected = Money(summary.monthIncome.minorUnits + diff.minorUnits,
          currency: summary.monthIncome.currency);
      txnBody = 'Creates a ${MoneyFormatter.magnitude(diff)} income entry that appears '
          'in Statistics${projectable ? ' — $monthName income becomes ${MoneyFormatter.magnitude(projected)}' : ''}.';
    } else {
      txnTitle = 'Record as expense or income';
      txnBody = 'Enter the actual balance first — the difference is then recorded '
          'as a real transaction that appears in Statistics.';
    }

    return ListView(
      padding: const EdgeInsets.only(bottom: 40),
      children: [
        _header(enabled: canSave, onSave: () => _save(sub, account, actual)),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: Insets.xl),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            GestureDetector(
              onTap: () => _pickSubAccount(popOnDismiss: false),
              child: Row(children: [
                if (account != null) ...[
                  GlyphBadge(glyph: account.initial, tone: account.colorTone, size: 26, fontSize: 11),
                  const SizedBox(width: 8),
                ],
                Flexible(
                    child: Text(label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppType.sans(12.5, weight: FontWeight.w500, color: AppColors.textSecondary))),
                const SizedBox(width: 5),
                const Text('›',
                    style: TextStyle(fontSize: 14, height: 1, color: AppColors.textTertiary)),
              ]),
            ),
            const SizedBox(height: 14),
            Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('RECORDED',
                      style: AppType.sans(10.5,
                          weight: FontWeight.w500,
                          color: AppColors.textTertiary,
                          letterSpacing: .6)),
                  const SizedBox(height: 5),
                  Text(MoneyFormatter.signed(recorded),
                      style: AppType.sans(17,
                          weight: FontWeight.w600, color: AppColors.textTertiary, numeric: true)),
                  // The model carries no last-updated timestamp; show the
                  // sub-account's real meta line when it has one, else nothing.
                  if (sub.metaLine != null && sub.metaLine!.isNotEmpty) ...[
                    const SizedBox(height: 3),
                    Text(sub.metaLine!,
                        style: AppType.sans(10.5, color: AppColors.textQuaternary)),
                  ],
                ]),
              ),
              const Padding(
                padding: EdgeInsets.only(bottom: 20),
                child: Text('→', style: TextStyle(fontSize: 18, color: Color(0xFFC6C9BE))),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('ACTUAL NOW',
                      style: AppType.sans(10.5,
                          weight: FontWeight.w500,
                          color: AppColors.textTertiary,
                          letterSpacing: .6)),
                  const SizedBox(height: 3),
                  Container(
                    decoration: const BoxDecoration(
                        border: Border(bottom: BorderSide(color: AppColors.green, width: 2))),
                    child: Row(children: [
                      Text(MoneyFormatter.symbol(recorded.currency),
                          style: AppType.sans(22, weight: FontWeight.w600, numeric: true)),
                      Expanded(
                        child: TextField(
                          controller: _actualController,
                          keyboardType:
                              const TextInputType.numberWithOptions(decimal: true, signed: true),
                          style: AppType.sans(22, weight: FontWeight.w600, numeric: true),
                          cursorColor: AppColors.green,
                          decoration: InputDecoration(
                            isDense: true,
                            contentPadding: const EdgeInsets.only(bottom: 2),
                            border: InputBorder.none,
                            hintText: MoneyFormatter.magnitude(recorded)
                                .replaceAll(MoneyFormatter.symbol(recorded.currency), ''),
                            hintStyle: AppType.sans(22,
                                weight: FontWeight.w600,
                                color: AppColors.textQuaternary,
                                numeric: true),
                          ),
                        ),
                      ),
                    ]),
                  ),
                ]),
              ),
            ]),
            const SizedBox(height: 16),
            _diffBanner(diff),
          ]),
        ),
        const SizedBox(height: 22),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: Insets.xl),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('HOW SHOULD THIS BE TREATED?', style: AppType.overline),
            const SizedBox(height: 9),
            _TreatmentOption(
              selected: _treatment == 0,
              title: 'Balance correction',
              body: correctionBody.toString(),
              onTap: () => setState(() => _treatment = 0),
            ),
            const SizedBox(height: 9),
            _TreatmentOption(
              selected: _treatment == 1,
              title: txnTitle,
              body: txnBody,
              onTap: () => setState(() => _treatment = 1),
            ),
          ]),
        ),
        const SizedBox(height: 18),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: Insets.xl),
          child: SurfaceCard(
            clip: true,
            padding: EdgeInsets.zero,
            child: Column(children: [
              InkWell(
                onTap: _pickDate,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
                  decoration: const BoxDecoration(
                      border: Border(bottom: BorderSide(color: AppColors.hairline))),
                  child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                    Text('Effective date', style: AppType.label),
                    Text(_dateLabel(), style: AppType.sans(13, weight: FontWeight.w500)),
                  ]),
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('Note (optional)', style: AppType.label),
                  const SizedBox(height: 3),
                  TextField(
                    controller: _noteController,
                    style: AppType.sans(13, weight: FontWeight.w500),
                    cursorColor: AppColors.green,
                    decoration: InputDecoration(
                      isDense: true,
                      contentPadding: EdgeInsets.zero,
                      border: InputBorder.none,
                      hintText: 'Add a note',
                      hintStyle: AppType.sans(13,
                          weight: FontWeight.w500, color: AppColors.textQuaternary),
                    ),
                  ),
                ]),
              ),
            ]),
          ),
        ),
        const SizedBox(height: 18),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: Insets.xl),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('ADJUSTMENT HISTORY', style: AppType.overline),
            const SizedBox(height: 9),
            SurfaceCard(
              clip: true,
              padding: EdgeInsets.zero,
              child: history.isEmpty
                  ? Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
                      child: Text('No past corrections for this account.',
                          style: AppType.sans(12, color: AppColors.textTertiary)),
                    )
                  : Column(children: [
                      for (final (i, t) in history.indexed)
                        _historyRow(t, sub, divider: i != history.length - 1),
                    ]),
            ),
          ]),
        ),
      ],
    );
  }

  Widget _diffBanner(Money diff) {
    final Color bg;
    final Color fg;
    final Color border;
    if (diff.isNegative) {
      bg = AppColors.terracottaTintBg;
      fg = AppColors.terracottaText;
      border = AppColors.terracotta.withValues(alpha: .2);
    } else if (diff.isPositive) {
      bg = AppColors.greenTintBg;
      fg = AppColors.green;
      border = AppColors.green.withValues(alpha: .25);
    } else {
      bg = AppColors.fillStrong;
      fg = AppColors.textSecondary;
      border = AppColors.hairlineStrong;
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(13),
        border: Border.all(color: border),
      ),
      child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
        Text('Difference', style: AppType.sans(12.5, weight: FontWeight.w500, color: fg)),
        Text(diff.isZero ? 'No change' : MoneyFormatter.withFlowSign(diff),
            style: AppType.sans(15, weight: FontWeight.w600, color: fg, numeric: true)),
      ]),
    );
  }

  Widget _historyRow(LedgerTransaction t, SubAccount sub, {required bool divider}) {
    final incoming = t.destination?.subAccountId == sub.id;
    final delta = Money(incoming ? t.amountMinor : -t.amountMinor, currency: t.currency);
    final label = '${t.date.day} ${_monthAbbr[t.date.month - 1]} · ${t.title}';
    return InkWell(
      onTap: () {
        if (GoRouter.maybeOf(context) != null) context.push('/txn/${t.id}');
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
        decoration: divider
            ? const BoxDecoration(border: Border(bottom: BorderSide(color: AppColors.hairline)))
            : null,
        child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
          Expanded(
            child: Text(label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppType.sans(12, color: AppColors.textSecondary)),
          ),
          const SizedBox(width: 8),
          Text(MoneyFormatter.withFlowSign(delta),
              style: AppType.sans(12.5,
                  weight: FontWeight.w500,
                  color: delta.isNegative ? AppColors.terracotta : AppColors.green,
                  numeric: true)),
        ]),
      ),
    );
  }
}

class _TreatmentOption extends StatelessWidget {
  const _TreatmentOption(
      {required this.selected, required this.title, required this.body, required this.onTap});
  final bool selected;
  final String title;
  final String body;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: AppColors.surface,
          borderRadius: BorderRadius.circular(15),
          border: Border.all(
              color: selected ? AppColors.green : AppColors.hairlineStrong,
              width: selected ? 1.5 : 1),
        ),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Container(
            width: 18,
            height: 18,
            margin: const EdgeInsets.only(top: 1),
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(
                  color: selected ? AppColors.green : const Color(0xFFC6C9BE),
                  width: selected ? 5 : 1.5),
            ),
          ),
          const SizedBox(width: 11),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, style: AppType.sans(13, weight: FontWeight.w600)),
              const SizedBox(height: 3),
              Text(body, style: AppType.sans(11.5, height: 1.5, color: AppColors.textSecondary)),
            ]),
          ),
        ]),
      ),
    );
  }
}
