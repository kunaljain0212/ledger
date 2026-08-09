import 'package:flutter/material.dart';

import '../core/theme/app_colors.dart';
import '../core/theme/app_typography.dart';
import '../domain/enums.dart';
import '../domain/models/ledger_transaction.dart';
import 'common.dart';
import 'money_text.dart';

/// Visual style (badge bg, badge fg, amount colour) per transaction kind.
/// Mirrors the design's `kindStyle` + amount-colour logic.
class KindStyle {
  const KindStyle(this.bg, this.fg, this.amountColor);
  final Color bg;
  final Color fg;
  final Color amountColor;

  static KindStyle of(TransactionKind kind) => switch (kind) {
        TransactionKind.expense => KindStyle(
            AppColors.terracottaTintBg, AppColors.terracotta, AppColors.textPrimary),
        TransactionKind.income => const KindStyle(
            AppColors.greenTintBg, AppColors.green, AppColors.green),
        TransactionKind.transfer => KindStyle(
            AppColors.fillStrong, AppColors.neutralFg, AppColors.neutralFg),
        TransactionKind.refund => const KindStyle(
            AppColors.greenTintBg, AppColors.green, AppColors.green),
        TransactionKind.adjustment => KindStyle(
            AppColors.amberTintBg, AppColors.amber, AppColors.neutralFg),
        TransactionKind.settlement => KindStyle(
            AppColors.fillStrong, AppColors.neutralFg, AppColors.neutralFg),
      };
}

/// Row subtitle: `tag-or-kind · account`. The payer's own split entry carries a
/// real account and shows it like any other expense; a participant's share
/// entry has no account by design (no cash moved) and shows "Shared" instead.
String transactionMeta(LedgerTransaction t, String? tagName) {
  final head = tagName ?? t.kind.label;
  final account = t.source?.label ?? t.destination?.label;
  final tail = account ??
      (t.sharedExpenseId != null && t.kind == TransactionKind.expense
          ? 'Shared'
          : null);
  return (tail == null || tail.isEmpty) ? head : '$head · $tail';
}

/// Chip shown next to a row title: refund/adjustment markers, or for a split,
/// who paid it — 'You paid' or the friend's first name, falling back to
/// "Shared" until the shared ledger has loaded. [payerNames] maps a
/// shared-expense id to a display name (see `sharedPayerNamesProvider`).
///
/// Settlement rows also carry a `sharedExpenseId`, but it is a *settlement* id,
/// so the expense-kind guard here is load-bearing — never widen it.
String? transactionFlag(LedgerTransaction t,
    {Map<String, String> payerNames = const {}}) {
  if (t.kind == TransactionKind.refund) return 'Refund';
  if (t.kind == TransactionKind.adjustment) return 'Not income';
  if (t.sharedExpenseId == null || t.kind != TransactionKind.expense) {
    return null;
  }
  final name = payerNames[t.sharedExpenseId];
  if (name == null || name.isEmpty) return 'Shared';
  return name == 'You' ? 'You paid' : name.split(' ').first;
}

/// A single transaction row: kind glyph, title (+ optional flag), meta, amount.
class TransactionRow extends StatelessWidget {
  const TransactionRow(
    this.txn, {
    super.key,
    required this.meta,
    this.flag,
    this.hidden = false,
    this.onTap,
    this.divider = true,
  });

  final LedgerTransaction txn;
  final String meta;
  final String? flag;
  final bool hidden;
  final VoidCallback? onTap;
  final bool divider;

  @override
  Widget build(BuildContext context) {
    final ks = KindStyle.of(txn.kind);
    final neutral = txn.kind == TransactionKind.transfer ||
        txn.kind == TransactionKind.adjustment;
    return InkWell(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: divider
            ? const BoxDecoration(
                border: Border(bottom: BorderSide(color: AppColors.hairline)))
            : null,
        child: Row(
          children: [
            GlyphBadge(glyph: txn.kind.glyph, tone: [ks.bg.toARGB32(), ks.fg.toARGB32()]),
            const SizedBox(width: 11),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(txn.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppType.rowTitle),
                      ),
                      if (flag != null && flag!.isNotEmpty) ...[
                        const SizedBox(width: 6),
                        _FlagChip(flag!),
                      ],
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(meta,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppType.rowMeta),
                ],
              ),
            ),
            const SizedBox(width: 8),
            MoneyText(
              txn.signedAmount,
              sign: neutral ? SignMode.none : SignMode.flow,
              hidden: hidden,
              color: ks.amountColor,
              style: AppType.amount,
            ),
          ],
        ),
      ),
    );
  }
}

class _FlagChip extends StatelessWidget {
  const _FlagChip(this.label);
  final String label;

  @override
  Widget build(BuildContext context) {
    // Refund/adjustment markers stay amber; split payer chips are neutral so a
    // list full of shared rows doesn't read as a list full of warnings.
    final soft = label == 'Refund' || label == 'Not income';
    return StatusChip(
      label,
      bg: soft ? AppColors.amberTintBg : AppColors.fill,
      fg: soft ? AppColors.amber : AppColors.textSecondary,
    );
  }
}
