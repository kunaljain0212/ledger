import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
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
import '../../domain/models/card_statement.dart';
import '../../domain/models/ledger_transaction.dart';
import '../../widgets/sheets.dart';

/// Records a real credit-card bill payment: writes a transfer transaction
/// (asset → card, never an expense) through [TransactionWriter], then splits the
/// paid amount across the card's outstanding statements oldest-first through
/// [StatementWriter]. Both persist; the card outstanding drops and the
/// statement(s) advance toward paid.
Future<void> showRecordPaymentSheet(
  BuildContext context, {
  required String cardAccountId,
}) {
  return showModalBottomSheet<void>(
    context: context,
    backgroundColor: AppColors.canvas,
    barrierColor: AppColors.scrim,
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(Radii.sheet))),
    builder: (ctx) => Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(ctx).viewInsets.bottom),
      child: _RecordPaymentSheet(cardAccountId: cardAccountId),
    ),
  );
}

class _RecordPaymentSheet extends ConsumerStatefulWidget {
  const _RecordPaymentSheet({required this.cardAccountId});
  final String cardAccountId;

  @override
  ConsumerState<_RecordPaymentSheet> createState() => _RecordPaymentSheetState();
}

class _RecordPaymentSheetState extends ConsumerState<_RecordPaymentSheet> {
  final _amountCtrl = TextEditingController();
  String? _sourceSubId;
  bool _saving = false;
  bool _seeded = false;

  @override
  void dispose() {
    _amountCtrl.dispose();
    super.dispose();
  }

  /// Statements for the card that still owe money, oldest cycle first.
  List<CardStatement> _unpaid(LedgerRepository repo) => repo
      .statementsForCard(widget.cardAccountId)
      .where((s) => !s.markedPaid && s.remaining.minorUnits > 0)
      .toList()
    ..sort((a, b) => a.periodEnd.compareTo(b.periodEnd));

  SubAccount? _firstAssetSub(LedgerRepository repo) {
    for (final a in repo.accounts) {
      if (a.isLiability) continue;
      final subs = repo.subsOf(a.id);
      if (subs.isNotEmpty) return subs.first;
    }
    return null;
  }

  String _subLabel(LedgerRepository repo, String? subId) {
    if (subId == null) return 'Select account';
    final sub = repo.subById(subId);
    if (sub == null) return 'Select account';
    return '${repo.accountById(sub.accountId)?.name ?? ''} · ${sub.name}';
  }

  Future<void> _pickSource(LedgerRepository repo) async {
    final items = [
      for (final a in repo.accounts)
        if (!a.isLiability)
          for (final s in repo.subsOf(a.id))
            PickerItem(
              id: s.id,
              label: '${a.name} · ${s.name}',
              meta: '${a.type.label} · ${MoneyFormatter.magnitude(s.balance)}',
              glyph: a.initial,
              tone: a.colorTone,
            ),
    ];
    final picked = await showPickerSheet(
      context,
      title: 'Pay from',
      searchHint: 'Search accounts',
      items: items,
      selectedId: _sourceSubId,
    );
    if (picked != null) setState(() => _sourceSubId = picked);
  }

  AccountRef? _ref(LedgerRepository repo, String? subId) {
    final sub = repo.subById(subId);
    if (sub == null) return null;
    return AccountRef(
      accountId: sub.accountId,
      subAccountId: sub.id,
      label: _subLabel(repo, subId),
    );
  }

  int get _amountMinor {
    final rupees = int.tryParse(_amountCtrl.text.trim()) ?? 0;
    return rupees <= 0 ? 0 : Money.fromMajor(rupees).minorUnits;
  }

  Future<void> _pay(LedgerRepository repo, Account card) async {
    final txnWriter = ref.read(transactionWriterProvider);
    final stmtWriter = ref.read(statementWriterProvider);
    final source = _ref(repo, _sourceSubId);
    final cardSub = repo.subsOf(card.id).firstOrNull;
    final dest = cardSub == null
        ? null
        : AccountRef(
            accountId: card.id,
            subAccountId: cardSub.id,
            label: card.name,
          );

    if (_amountMinor <= 0) {
      _snack('Enter an amount to pay');
      return;
    }
    if (source == null || dest == null) {
      _snack('Choose an account to pay from');
      return;
    }
    if (source.subAccountId == dest.subAccountId) {
      _snack("Can't pay a card from itself");
      return;
    }
    if (txnWriter == null || stmtWriter == null) {
      _snack("Not signed in — can't save yet.");
      return;
    }

    final txn = LedgerTransaction(
      id: 't_${DateTime.now().microsecondsSinceEpoch}',
      kind: TransactionKind.transfer,
      title: '${card.name} bill payment',
      amountMinor: _amountMinor,
      date: DateTime.now(),
      source: source,
      destination: dest,
      creationSource: CreationSource.manual,
    );

    setState(() => _saving = true);
    try {
      await txnWriter.create(txn);
      await stmtWriter.applyPayment(_unpaid(repo), _amountMinor);
      if (mounted) {
        // Snack first: after the pop this sheet's context is gone.
        _snack('Payment recorded · ${MoneyFormatter.magnitude(txn.amount)}');
        Navigator.of(context).pop();
      }
    } catch (_) {
      if (mounted) {
        setState(() => _saving = false);
        _snack("Couldn't record the payment — nothing was written.");
      }
    }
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
    final card = repo.accountById(widget.cardAccountId);
    if (card == null) return const SizedBox.shrink();

    final unpaid = _unpaid(repo);
    final totalRemaining =
        unpaid.fold(0, (s, st) => s + st.remaining.minorUnits);

    if (!_seeded) {
      _seeded = true;
      _sourceSubId ??= _firstAssetSub(repo)?.id;
      if (totalRemaining > 0) {
        _amountCtrl.text = (totalRemaining ~/ 100).toString();
      }
    }

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(Insets.xl, 10, Insets.xl, 18),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Center(
            child: Container(
                width: 38,
                height: 4,
                decoration: BoxDecoration(
                    color: AppColors.hairlineStrong, borderRadius: BorderRadius.circular(3))),
          ),
          const SizedBox(height: 16),
          Text('Record payment', style: AppType.sans(17, weight: FontWeight.w600)),
          const SizedBox(height: 4),
          Text(
            totalRemaining > 0
                ? '${MoneyFormatter.magnitude(Money(totalRemaining))} outstanding across ${unpaid.length} statement${unpaid.length == 1 ? '' : 's'}'
                : 'No statement is currently due. This still records a payment transfer to the card.',
            style: AppType.sans(12, height: 1.5, color: AppColors.textTertiary),
          ),
          const SizedBox(height: 18),
          Container(
            decoration: BoxDecoration(
              color: AppColors.surface,
              borderRadius: BorderRadius.circular(Radii.card),
              border: Border.all(color: AppColors.hairline),
            ),
            child: Column(children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                child: Row(children: [
                  SizedBox(width: 64, child: Text('Amount', style: AppType.label.copyWith(fontWeight: FontWeight.w500))),
                  Text(MoneyFormatter.ledgerSymbol, style: AppType.sans(15, weight: FontWeight.w500, color: AppColors.textSecondary)),
                  const SizedBox(width: 4),
                  Expanded(
                    child: TextField(
                      controller: _amountCtrl,
                      keyboardType: TextInputType.number,
                      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                      onChanged: (_) => setState(() {}),
                      style: AppType.sans(16, weight: FontWeight.w600),
                      cursorColor: AppColors.green,
                      decoration: InputDecoration(
                        isDense: true,
                        border: InputBorder.none,
                        hintText: '0',
                        hintStyle: AppType.sans(16, weight: FontWeight.w600, color: AppColors.textQuaternary),
                      ),
                    ),
                  ),
                ]),
              ),
              const Divider(height: 1, color: AppColors.hairline),
              InkWell(
                onTap: () => _pickSource(repo),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
                  child: Row(children: [
                    SizedBox(width: 64, child: Text('From', style: AppType.label.copyWith(fontWeight: FontWeight.w500))),
                    Expanded(child: Text(_subLabel(repo, _sourceSubId), style: AppType.sans(13.5, weight: FontWeight.w500))),
                    const Icon(Icons.chevron_right, size: 18, color: Color(0xFFC6C9BE)),
                  ]),
                ),
              ),
            ]),
          ),
          const SizedBox(height: 10),
          Text('Bill payments are recorded as a transfer, never an expense, so they are not double-counted in spending.',
              style: AppType.sans(11, height: 1.5, color: AppColors.textTertiary)),
          const SizedBox(height: 16),
          GestureDetector(
            onTap: _saving ? null : () => _pay(repo, card),
            child: Container(
              height: 48,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: _amountMinor > 0 ? AppColors.green : AppColors.fillStrong,
                borderRadius: BorderRadius.circular(Radii.button),
              ),
              child: _saving
                  ? const SizedBox(
                      width: 18, height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2, color: Color(0xFFEAF3EC)))
                  : Text(
                      _amountMinor > 0
                          ? 'Pay ${MoneyFormatter.magnitude(Money(_amountMinor))}'
                          : 'Enter an amount',
                      style: AppType.sans(14, weight: FontWeight.w600,
                          color: _amountMinor > 0 ? const Color(0xFFEAF3EC) : AppColors.textQuaternary)),
            ),
          ),
        ]),
      ),
    );
  }
}
