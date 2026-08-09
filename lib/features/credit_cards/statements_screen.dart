import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/money/money_formatter.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/app_typography.dart';
import '../../data/providers.dart';
import '../../domain/enums.dart';
import '../../domain/models/card_statement.dart';
import '../../widgets/async.dart';
import '../../widgets/common.dart';
import '../../widgets/sheets.dart';

/// Statements list — the user's real frozen billing cycles for the card, with
/// status derived from each statement's due date.
class StatementsScreen extends ConsumerWidget {
  const StatementsScreen({super.key, this.cardAccountId});
  final String? cardAccountId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final repo = ref.watch(ledgerRepositoryProvider);
    final hidden = ref.watch(hiddenBalanceProvider);
    final card = cardAccountId != null
        ? repo.accountById(cardAccountId!)
        : repo.accounts.where((a) => a.isCard).firstOrNull;
    final statements = card == null ? <CardStatement>[] : repo.statementsForCard(card.id);

    return Scaffold(
      backgroundColor: AppColors.canvas,
      body: SafeArea(
        bottom: false,
        child: ListView(
          padding: const EdgeInsets.only(bottom: 40),
          children: [
            BackHeader(label: card?.name ?? 'Card'),
            const SizedBox(height: 14),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: Insets.xl),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('Statements', style: AppType.screenTitle),
                const SizedBox(height: 5),
                Text('Each statement is frozen on the generation day and cannot be edited afterwards.',
                    style: AppType.sans(12, height: 1.5, color: AppColors.textTertiary)),
              ]),
            ),
            const SizedBox(height: 18),
            if (statements.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: Insets.xl),
                // Nothing to show yet may just mean the ledger is still loading.
                child: !repo.loaded
                    ? const SurfaceCard(
                        clip: true, padding: EdgeInsets.zero, child: ShimmerRows(rows: 3))
                    : SurfaceCard(
                        padding: const EdgeInsets.all(18),
                        child: Center(
                            child: Text('No statements generated yet.',
                                style: AppType.sans(12.5, color: AppColors.textTertiary))),
                      ),
              )
            else
              for (final (i, s) in statements.indexed) ...[
                if (i != 0) const SizedBox(height: 9),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: Insets.xl),
                  child: GestureDetector(
                    onTap: () => context.push('/statement', extra: s.id),
                    child: SurfaceCard(
                      padding: const EdgeInsets.all(14),
                      child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                        Expanded(
                          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Text(_period(s), style: AppType.sans(13.5, weight: FontWeight.w600)),
                            const SizedBox(height: 3),
                            Text(_meta(s, hidden),
                                maxLines: 1, overflow: TextOverflow.ellipsis, style: AppType.rowMeta),
                          ]),
                        ),
                        const SizedBox(width: 10),
                        Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
                          Text(hidden ? MoneyFormatter.hiddenMask : MoneyFormatter.magnitude(s.statement),
                              style: AppType.sans(15, weight: FontWeight.w600, numeric: true)),
                          const SizedBox(height: 5),
                          _chip(s.status()),
                        ]),
                      ]),
                    ),
                  ),
                ),
              ],
          ],
        ),
      ),
    );
  }

  String _period(CardStatement s) => '${_d(s.periodStart)} – ${_d(s.periodEnd)}';
  String _meta(CardStatement s, bool hidden) {
    final status = s.status();
    if (status == StatementStatus.paid) return 'Paid';
    if (status == StatementStatus.partiallyPaid) {
      final remaining = hidden ? MoneyFormatter.hiddenMask : MoneyFormatter.magnitude(s.remaining);
      return 'Due ${s.dueDate != null ? _d(s.dueDate!) : ''} · $remaining remaining';
    }
    return s.dueDate != null ? 'Due ${_d(s.dueDate!)}' : 'No due date';
  }

  static Widget _chip(StatementStatus s) {
    final (label, bg, fg) = switch (s) {
      StatementStatus.paid => ('Paid', AppColors.greenTintBg, AppColors.green),
      StatementStatus.partiallyPaid => ('Partially paid', AppColors.amberTintBg, AppColors.amber),
      StatementStatus.overdue => ('Overdue', AppColors.terracottaTintBg, AppColors.terracotta),
      StatementStatus.due => ('Due', AppColors.amberTintBg, AppColors.amber),
    };
    return StatusChip(label, bg: bg, fg: fg);
  }

  static String _d(DateTime d) {
    const m = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    return '${d.day} ${m[d.month - 1]}';
  }
}
