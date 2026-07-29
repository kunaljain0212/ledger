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

/// Row subtitle: `tag-or-kind · account`. A shared expense shows "Shared"
/// in place of the account (the participant's own share has no account at all).
String transactionMeta(LedgerTransaction t, String? tagName) {
  final head = tagName ?? t.kind.label;
  final tail = t.sharedExpenseId != null && t.kind == TransactionKind.expense
      ? 'Shared'
      : (t.source?.label ?? t.destination?.label);
  return (tail == null || tail.isEmpty) ? head : '$head · $tail';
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
    final soft = label == 'Refund' || label == 'Not income' || label == 'Shared';
    return StatusChip(
      label,
      bg: soft ? AppColors.amberTintBg : AppColors.fill,
      fg: soft ? AppColors.amber : AppColors.textSecondary,
    );
  }
}
