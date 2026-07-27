import 'package:flutter/material.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/app_typography.dart';
import '../../widgets/common.dart';
import '../../widgets/sheets.dart';

/// A reference gallery of the shared states reused across every screen —
/// empty, loading, error, success, and the tricky money edge cases.
class EdgeCasesScreen extends StatelessWidget {
  const EdgeCasesScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.canvas,
      body: SafeArea(
        bottom: false,
        child: ListView(
          padding: const EdgeInsets.only(bottom: 116),
          children: [
            const BackHeader(label: 'More'),
            const SizedBox(height: 14),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: Insets.xl),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Edge cases', style: AppType.sans(22, weight: FontWeight.w600, height: 1.2)),
                  const SizedBox(height: 4),
                  Text('Patterns reused across every screen.',
                      style: AppType.sans(11.5, height: 1.5, color: AppColors.textTertiary)),
                ],
              ),
            ),
            const SizedBox(height: 16),
            _pad(const _EmptyCard()),
            const SizedBox(height: 12),
            _pad(const _SkeletonCard()),
            const SizedBox(height: 12),
            _pad(const _ErrorCard()),
            const SizedBox(height: 12),
            _pad(const _SuccessSnackbar()),
            const SizedBox(height: 12),
            _pad(const _NegativeNetWorthCard()),
            const SizedBox(height: 12),
            _pad(const _MultiCurrencyCard()),
            const SizedBox(height: 12),
            _pad(const _LargeValuesCard()),
          ],
        ),
      ),
    );
  }

  Widget _pad(Widget child) =>
      Padding(padding: const EdgeInsets.symmetric(horizontal: Insets.xl), child: child);
}

/// Empty state: "No accounts yet" with a primary CTA.
class _EmptyCard extends StatelessWidget {
  const _EmptyCard();

  @override
  Widget build(BuildContext context) {
    return SurfaceCard(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 22),
      child: Column(
        children: [
          Container(
            width: 40,
            height: 40,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: AppColors.fill,
              borderRadius: BorderRadius.circular(13),
            ),
            child: const Icon(Icons.table_rows_outlined, size: 18, color: Color(0xFF9A9D94)),
          ),
          const SizedBox(height: 11),
          Text('No accounts yet', style: AppType.sans(14, weight: FontWeight.w600)),
          const SizedBox(height: 5),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 230),
            child: Text(
              'Add where your money sits — a bank, cash, or a credit card. You can enter balances now and correct them later.',
              textAlign: TextAlign.center,
              style: AppType.sans(11.5, height: 1.5, color: AppColors.textTertiary),
            ),
          ),
          const SizedBox(height: 13),
          Container(
            height: 38,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: AppColors.inkCard,
              borderRadius: BorderRadius.circular(Radii.badge),
            ),
            child: Text('Add first account',
                style: AppType.sans(12.5, weight: FontWeight.w600, color: AppColors.textOnInk)),
          ),
        ],
      ),
    );
  }
}

/// Loading skeleton: shimmer-free grey bars.
class _SkeletonCard extends StatelessWidget {
  const _SkeletonCard();

  @override
  Widget build(BuildContext context) {
    return SurfaceCard(
      padding: const EdgeInsets.all(15),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('LOADING SKELETON',
              style: AppType.sans(10,
                  weight: FontWeight.w600,
                  color: AppColors.textTertiary,
                  letterSpacing: 1.2)),
          const SizedBox(height: 11),
          const _Bar(heightFactor: 14, widthFactor: 0.55, radius: 5),
          const SizedBox(height: 10),
          const _Bar(heightFactor: 32, widthFactor: 0.72, radius: 7),
          const SizedBox(height: 12),
          Row(
            children: const [
              Expanded(child: _Bar(heightFactor: 52, widthFactor: 1, radius: 11)),
              SizedBox(width: 9),
              Expanded(child: _Bar(heightFactor: 52, widthFactor: 1, radius: 11)),
            ],
          ),
        ],
      ),
    );
  }
}

class _Bar extends StatelessWidget {
  const _Bar({required this.heightFactor, required this.widthFactor, required this.radius});
  final double heightFactor;
  final double widthFactor;
  final double radius;

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: Alignment.centerLeft,
      child: FractionallySizedBox(
        widthFactor: widthFactor,
        child: Container(
          height: heightFactor,
          decoration: BoxDecoration(
            color: AppColors.fillStrong,
            borderRadius: BorderRadius.circular(radius),
          ),
        ),
      ),
    );
  }
}

/// Error card: something failed, entry preserved.
class _ErrorCard extends StatelessWidget {
  const _ErrorCard();

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(13),
      decoration: BoxDecoration(
        color: AppColors.terracottaTintBg,
        borderRadius: BorderRadius.circular(Radii.field),
        border: Border.all(color: const Color(0x38A8402C)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text("Couldn't save this transaction",
              style: AppType.sans(12.5, weight: FontWeight.w600, color: AppColors.terracottaText)),
          const SizedBox(height: 3),
          Text('Device storage is full. Nothing was written — your entry is kept in the form.',
              style: AppType.sans(11.5, height: 1.5, color: const Color(0xFF96574A))),
          const SizedBox(height: 8),
          Text('Try again',
              style: AppType.sans(12, weight: FontWeight.w600, color: AppColors.terracottaText)),
        ],
      ),
    );
  }
}

/// Success snackbar: dark pill with an "Undo" affordance.
class _SuccessSnackbar extends StatelessWidget {
  const _SuccessSnackbar();

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: AppColors.inkCard,
        borderRadius: BorderRadius.circular(13),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text('Expense saved · ₹2,460',
              style: AppType.sans(12.5, weight: FontWeight.w500, color: AppColors.textOnInk)),
          Text('Undo',
              style: AppType.sans(12.5, weight: FontWeight.w600, color: AppColors.greenOnInk)),
        ],
      ),
    );
  }
}

/// Negative net worth: serif number in terracotta with a minus glyph.
class _NegativeNetWorthCard extends StatelessWidget {
  const _NegativeNetWorthCard();

  @override
  Widget build(BuildContext context) {
    return SurfaceCard(
      padding: const EdgeInsets.all(15),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Negative net worth',
              style: AppType.sans(12.5, weight: FontWeight.w600)),
          const SizedBox(height: 6),
          Text('− ₹42,180', style: AppType.serif(30, color: AppColors.terracotta)),
          const SizedBox(height: 5),
          Text(
            'Card debt exceeds assets. Shown with a minus glyph and the label "owed", never colour alone.',
            style: AppType.sans(11, height: 1.5, color: AppColors.textTertiary),
          ),
        ],
      ),
    );
  }
}

/// Multiple currencies: totals stay separated (no FX in v1).
class _MultiCurrencyCard extends StatelessWidget {
  const _MultiCurrencyCard();

  @override
  Widget build(BuildContext context) {
    return SurfaceCard(
      padding: const EdgeInsets.all(15),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Multiple currencies', style: AppType.sans(12.5, weight: FontWeight.w600)),
          const SizedBox(height: 9),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: const [
              _CurrencyTotal(amount: '₹8,09,500', meta: 'INR · 6 accounts'),
              SizedBox(width: 16),
              _CurrencyTotal(amount: r'$1,240', meta: 'USD · 1 account'),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            'Totals stay separated — no exchange rates exist in v1, so a combined number would be invented.',
            style: AppType.sans(11, height: 1.5, color: AppColors.textTertiary),
          ),
        ],
      ),
    );
  }
}

class _CurrencyTotal extends StatelessWidget {
  const _CurrencyTotal({required this.amount, required this.meta});
  final String amount;
  final String meta;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(amount, style: AppType.sans(15, weight: FontWeight.w600, numeric: true)),
        Text(meta, style: AppType.sans(10.5, color: AppColors.textTertiary)),
      ],
    );
  }
}

/// Very large and long values: amounts shrink before wrapping; titles ellipsise.
class _LargeValuesCard extends StatelessWidget {
  const _LargeValuesCard();

  @override
  Widget build(BuildContext context) {
    return SurfaceCard(
      padding: const EdgeInsets.all(15),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Very large and long values',
              style: AppType.sans(12.5, weight: FontWeight.w600)),
          const SizedBox(height: 8),
          Text('₹4,32,17,85,000',
              style: AppType.sans(16, weight: FontWeight.w600, numeric: true)),
          const SizedBox(height: 8),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 210),
            child: Text(
              'Reimbursement — Bengaluru offsite hotel and travel',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              softWrap: false,
              style: AppType.sans(13, weight: FontWeight.w500),
            ),
          ),
          const SizedBox(height: 6),
          Text(
            'Amounts shrink one step before wrapping and never truncate; titles ellipsise and show in full on the detail screen.',
            style: AppType.sans(11, height: 1.5, color: AppColors.textTertiary),
          ),
        ],
      ),
    );
  }
}
