import 'package:flutter/material.dart';

import '../core/money/money.dart';
import '../core/money/money_formatter.dart';
import '../core/theme/app_colors.dart';
import '../core/theme/app_spacing.dart';
import '../core/theme/app_typography.dart';
import '../data/firestore/shared_providers.dart';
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

/// True when this row is one side of a split with a friend — the payer's full
/// charge or a participant's own share.
///
/// Settlement rows also carry a `sharedExpenseId`, but it is a *settlement* id,
/// so the expense-kind guard here is load-bearing — never widen it. Derived from
/// the transaction alone, so a split reads as a split on the first frame,
/// before the shared pull lands.
bool isSplitRow(LedgerTransaction t) =>
    t.sharedExpenseId != null && t.kind == TransactionKind.expense;

/// Row subtitle.
///
/// * split → `Tag · Ketan paid ₹3,606 · 3 ways` (who paid and how it divides;
///   the payer's name is the information people scan for)
/// * transfer → `HDFC · Savings → ICICI · Credit Card` (both sides; the ⇄ glyph
///   already says "transfer", so the word is dropped)
/// * everything else → `tag-or-kind · account`
String transactionMeta(LedgerTransaction t, String? tagName,
    {SplitRowInfo? split}) {
  if (t.kind == TransactionKind.transfer) {
    final from = t.source?.label;
    final to = t.destination?.label;
    if (from != null && to != null) return '$from → $to';
    if (from != null || to != null) return (from ?? to)!;
    return tagName ?? t.kind.label;
  }
  final head = tagName ?? t.kind.label;
  if (isSplitRow(t)) {
    if (split == null) return head; // Figures arrive with the shared pull.
    // The whole bill is yours: naming it would repeat the row amount, and "1
    // ways" is not a division worth spelling out.
    if (split.isWholeBillYours) {
      return '$head · ${split.payerFirstName} paid · all yours';
    }
    final bill =
        MoneyFormatter.magnitude(Money(split.billTotalMinor, currency: split.currency));
    final ways = split.ways == 1 ? '1 way' : '${split.ways} ways';
    return '$head · ${split.payerFirstName} paid $bill · $ways';
  }
  final account = t.source?.label ?? t.destination?.label;
  return (account == null || account.isEmpty) ? head : '$head · $account';
}

/// Chip shown next to a row title. The chip slot carries *state* only: who paid
/// a split moved to the meta line, so a list of splits no longer reads as a list
/// of identical chips.
String? transactionFlag(LedgerTransaction t, {SplitRowInfo? split}) {
  if (t.kind == TransactionKind.refund) return 'Refund';
  if (t.kind == TransactionKind.adjustment) return 'Not income';
  if (isSplitRow(t) && (split?.myShareDisputed ?? false)) return 'Disputed';
  return null;
}

/// A single transaction row: kind glyph, title (+ optional state chip), meta,
/// amount. Split rows additionally carry the forking-arrow badge with a
/// participant count, a proportion bar and the share as a sub-amount.
class TransactionRow extends StatelessWidget {
  const TransactionRow(
    this.txn, {
    super.key,
    required this.meta,
    this.flag,
    this.split,
    this.hidden = false,
    this.onTap,
    this.divider = true,
  });

  final LedgerTransaction txn;
  final String meta;
  final String? flag;

  /// Non-null once the shared pull has landed for a split row.
  final SplitRowInfo? split;
  final bool hidden;
  final VoidCallback? onTap;
  final bool divider;

  @override
  Widget build(BuildContext context) {
    final ks = KindStyle.of(txn.kind);
    final neutral = txn.kind == TransactionKind.transfer ||
        txn.kind == TransactionKind.adjustment;
    final isSplit = isSplitRow(txn);
    final disputed = split?.myShareDisputed ?? false;
    // At large text sizes the row must grow, not clip: the secondary lines get a
    // second line and the decorative bar is dropped entirely.
    final scale = MediaQuery.textScalerOf(context).scale(12) / 12;
    final roomy = scale > 1.3;
    return InkWell(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: divider
            ? const BoxDecoration(
                border: Border(bottom: BorderSide(color: AppColors.hairline)))
            : null,
        // The amount column is measured at its natural width (money must never
        // be squeezed) but capped so it cannot crowd the title out of the row
        // at large text scales — there the sub-amount wraps instead.
        child: LayoutBuilder(
          builder: (context, box) => Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (isSplit)
              SplitBadge(count: split?.ways, disputed: disputed)
            else
              GlyphBadge(
                  glyph: txn.kind.glyph,
                  tone: [ks.bg.toARGB32(), ks.fg.toARGB32()]),
            const SizedBox(width: 11),
            // The title side is the only flexible one: amounts are measured at
            // their natural width and must never be squeezed — a clipped money
            // figure is worse than a truncated title.
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // The title gives up space first; the chip keeps its natural
                  // width. A Row lays inflexible children out unconstrained, so
                  // the chip is capped at the line width — without that cap, a
                  // long label on a narrow row overflows by a hair instead of
                  // ellipsising.
                  LayoutBuilder(
                    builder: (context, box) => Row(
                      children: [
                        Expanded(
                          child: Text(txn.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: AppType.rowTitle),
                        ),
                        if (flag != null && flag!.isNotEmpty) ...[
                          const SizedBox(width: 6),
                          ConstrainedBox(
                            // Line width minus the gap: capping at the full line
                            // still overflows by the gap on a narrow row.
                            constraints: BoxConstraints(
                                maxWidth: (box.maxWidth - 6).clamp(0, box.maxWidth)),
                            child: StatusChip(flag!,
                                bg: AppColors.amberTintBg, fg: AppColors.amber),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(meta,
                      maxLines: roomy ? 2 : 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppType.rowMeta),
                  // The bar's row height is reserved even before the shared pull
                  // lands, so filling it in never shifts the layout.
                  if (isSplit && !roomy) ...[
                    const SizedBox(height: 6),
                    SizedBox(
                      height: 4,
                      child: hidden || split == null
                          // A visible ratio would leak the split while balances
                          // are hidden.
                          ? null
                          : _ProportionBar(
                              fraction: split!.billTotalMinor == 0
                                  ? 0
                                  : split!.myShareMinor / split!.billTotalMinor,
                              disputed: disputed),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(width: 8),
            ConstrainedBox(
              constraints: BoxConstraints(maxWidth: box.maxWidth * .62),
              child: Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                MoneyText(
                  txn.signedAmount,
                  sign: neutral ? SignMode.none : SignMode.flow,
                  hidden: hidden,
                  color: disputed ? AppColors.textSecondary : ks.amountColor,
                  // A disputed share counts in no total on any screen — the
                  // strike-through says so without a second colour.
                  style: disputed
                      ? AppType.amount
                          .copyWith(decoration: TextDecoration.lineThrough)
                      : AppType.amount,
                ),
                if (isSplit && split != null && _subAmount(split!) != null) ...[
                  const SizedBox(height: 2),
                  Text(
                    _subAmount(split!)!,
                    // Never wraps at normal sizes; allowed to at large ones,
                    // where the row is meant to grow rather than clip.
                    softWrap: roomy,
                    maxLines: roomy ? 2 : 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppType.sans(10,
                        weight: FontWeight.w500,
                        numeric: true,
                        color: disputed
                            ? AppColors.terracottaText
                            : AppColors.textSecondary),
                  ),
                ],
              ],
              ),
            ),
          ],
          ),
        ),
      ),
    );
  }

  /// The quiet second figure under the row amount. The row amount already shows
  /// the share when a friend paid, so this names the bill instead — never the
  /// same number twice.
  String? _subAmount(SplitRowInfo s) {
    if (s.myShareDisputed) return 'share disputed';
    if (s.myShareMinor == 0) return 'not your expense';
    // Share and bill are the same figure, which the row amount already shows —
    // the meta line carries "all yours" instead.
    if (s.isWholeBillYours) return null;
    String money(int minor) => hidden
        ? MoneyFormatter.hiddenMask
        : MoneyFormatter.magnitude(Money(minor, currency: s.currency));
    return s.iPaid ? 'yours ${money(s.myShareMinor)}' : 'of ${money(s.billTotalMinor)}';
  }
}

/// The forking-arrow badge that marks a split, with the participant count on
/// its corner. Same geometry as [GlyphBadge] so rows keep their rhythm.
class SplitBadge extends StatelessWidget {
  const SplitBadge({super.key, this.count, this.disputed = false, this.size = 34});

  /// Null until the shared pull lands — the badge renders without the pill.
  final int? count;
  final bool disputed;
  final double size;

  @override
  Widget build(BuildContext context) {
    final fg = disputed ? AppColors.terracotta : AppColors.green;
    return Semantics(
      label: count == null
          ? 'Split expense'
          : 'Split expense, $count people${disputed ? ', share disputed' : ''}',
      excludeSemantics: true,
      child: SizedBox(
      width: size,
      height: size,
      child: Stack(clipBehavior: Clip.none, children: [
        Container(
          width: size,
          height: size,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: disputed ? AppColors.terracottaTintBg : AppColors.greenTintBg,
            borderRadius: BorderRadius.circular(Radii.badge),
          ),
          child: CustomPaint(
            size: Size.square(size / 2),
            painter: ForkArrowPainter(fg),
          ),
        ),
        if (count != null)
          Positioned(
            right: -4,
            bottom: -4,
            child: Container(
              constraints: const BoxConstraints(minWidth: 15, minHeight: 15),
              padding: const EdgeInsets.symmetric(horizontal: 3),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: AppColors.inkCard,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: AppColors.surface, width: 1.5),
              ),
              child: Text('$count',
                  style: AppType.sans(8.5,
                      weight: FontWeight.w600,
                      color: AppColors.textOnInk,
                      numeric: true)),
            ),
          ),
      ]),
      ),
    );
  }
}

/// One line in, two arrowheads out — the split marker from the design
/// prototype, on a 24×24 grid.
class ForkArrowPainter extends CustomPainter {
  const ForkArrowPainter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final k = size.width / 24;
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.9 * k * (24 / 17) // spec stroke at the 17px row size
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final path = Path()
      ..moveTo(3 * k, 12 * k)
      ..lineTo(7.5 * k, 12 * k)
      ..lineTo(11 * k, 6.5 * k)
      ..lineTo(17 * k, 6.5 * k)
      ..moveTo(11 * k, 17.5 * k)
      ..lineTo(7.5 * k, 12 * k)
      ..moveTo(11 * k, 17.5 * k)
      ..lineTo(17 * k, 17.5 * k)
      // Arrowheads on both outgoing lines.
      ..moveTo(16.5 * k, 4 * k)
      ..lineTo(19 * k, 6.5 * k)
      ..lineTo(16.5 * k, 9 * k)
      ..moveTo(16.5 * k, 15 * k)
      ..lineTo(19 * k, 17.5 * k)
      ..lineTo(16.5 * k, 20 * k);
    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(covariant ForkArrowPainter old) => old.color != color;
}

/// How much of the bill is this user's share: 84×4. Partial shares are clamped
/// to 8–92 % so a sliver is still visible and a near-total share still reads as
/// "somebody else is on this split" — but a share that *is* the whole bill fills
/// the bar, because a gap there says the opposite of the truth.
class _ProportionBar extends StatelessWidget {
  const _ProportionBar({required this.fraction, required this.disputed});
  final double fraction;
  final bool disputed;

  @override
  Widget build(BuildContext context) {
    final base = disputed ? AppColors.terracotta : AppColors.green;
    return Semantics(
      label: disputed
          ? 'Share disputed'
          : 'Your share is ${(fraction * 100).round()} percent of the bill',
      child: Container(
        width: 84,
        height: 4,
        decoration: BoxDecoration(
          color: base.withValues(alpha: .13),
          borderRadius: BorderRadius.circular(3),
        ),
        child: FractionallySizedBox(
          alignment: Alignment.centerLeft,
          widthFactor: fraction <= 0
              ? 0
              : (fraction >= 1 ? 1.0 : fraction.clamp(0.08, 0.92)),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: base,
              borderRadius: BorderRadius.circular(3),
            ),
          ),
        ),
      ),
    );
  }
}
