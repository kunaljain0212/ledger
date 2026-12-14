import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/money/money_formatter.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/app_typography.dart';
import '../../data/firestore/firebase_providers.dart';
import '../../data/firestore/shared_providers.dart';
import '../../data/providers.dart';
import '../../data/statement_transactions.dart';
import '../../domain/enums.dart';
import '../../widgets/async.dart';
import '../../widgets/common.dart';
import '../../widgets/sheets.dart';
import '../../widgets/transaction_row.dart';
import 'record_payment_sheet.dart';

/// Statement details — shows how the remaining amount was reached from the real
/// statement snapshot and its included transactions. Payments and refunds are
/// listed separately; only payments change the paid status.
class StatementDetailScreen extends ConsumerWidget {
  const StatementDetailScreen({super.key, this.statementId});
  final String? statementId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final repo = ref.watch(ledgerRepositoryProvider);
    final splits = ref.watch(splitRowInfoProvider);
    final hidden = ref.watch(hiddenBalanceProvider);
    final statement = statementId != null
        ? repo.statements.where((s) => s.id == statementId).firstOrNull
        : repo.statements.where((s) => s.status() != StatementStatus.paid).firstOrNull ??
            repo.statements.firstOrNull;

    if (statement == null) {
      return Scaffold(
        backgroundColor: AppColors.canvas,
        body: SafeArea(
          // Statements may still be in flight — shimmer the summary card rather
          // than declaring none exist.
          child: !repo.loaded
              ? Column(crossAxisAlignment: CrossAxisAlignment.start, children: const [
                  BackHeader(label: 'Statements'),
                  SizedBox(height: 14),
                  Padding(
                    padding: EdgeInsets.symmetric(horizontal: Insets.xl),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      ShimmerBox(width: 80, height: 20, radius: Radii.badge),
                      SizedBox(height: 10),
                      ShimmerBox(width: 210, height: 22),
                      SizedBox(height: 18),
                      SurfaceCard(
                          clip: true, padding: EdgeInsets.zero, child: ShimmerRows(rows: 3)),
                    ]),
                  ),
                ])
              : Column(children: [
                  const BackHeader(label: 'Statements'),
                  const SizedBox(height: 48),
                  Text('Statement not found', style: AppType.sans(15, weight: FontWeight.w600)),
                  const SizedBox(height: 6),
                  Text('No statements have been generated yet.',
                      style: AppType.sans(12.5, color: AppColors.textTertiary)),
                ]),
        ),
      );
    }

    // Included transactions: prefer stored ids, else fall back to the card's
    // transactions within the billing period.
    final localIncluded = statement.transactionIds.isNotEmpty
        ? repo.transactions.where((t) => statement.transactionIds.contains(t.id)).toList()
        : repo
            .transactionsForAccount(statement.cardAccountId)
            .where((t) =>
                !t.date.isBefore(statement.periodStart) && !t.date.isAfter(statement.periodEnd))
            .toList();
    final included = ref.watch(statementTransactionsProvider(statement.id))
            .valueOrNull ?? localIncluded;

    final status = statement.status();
    final chip = _statusChip(status);

    return Scaffold(
      backgroundColor: AppColors.canvas,
      body: SafeArea(
        bottom: false,
        child: ListView(
          padding: const EdgeInsets.only(bottom: 40),
          children: [
            const BackHeader(label: 'Statements'),
            const SizedBox(height: 14),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: Insets.xl),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                StatusChip(chip.$1, bg: chip.$2, fg: chip.$3),
                const SizedBox(height: 10),
                Text('${_d(statement.periodStart)} – ${_d(statement.periodEnd)} ${statement.periodEnd.year}',
                    style: AppType.sans(22, weight: FontWeight.w600, height: 1.25)),
                const SizedBox(height: 4),
                Text(statement.dueDate == null
                    ? 'No due date'
                    : 'Due ${_d(statement.dueDate!)} ${statement.dueDate!.year}',
                    style: AppType.sans(12, color: AppColors.textTertiary)),
              ]),
            ),
            const SizedBox(height: 18),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: Insets.xl),
              child: SurfaceCard(
                padding: const EdgeInsets.all(16),
                child: Column(children: [
                  _line(
                      'Statement amount',
                      hidden ? MoneyFormatter.hiddenMask : MoneyFormatter.magnitude(statement.statement),
                      AppColors.textPrimary),
                  // The first statement of a card added mid-cycle also bills the
                  // balance it was set up with, so the total is deliberately
                  // larger than the transactions listed below.
                  if (statement.openingMinor != 0) ...[
                    const SizedBox(height: 6),
                    _line(
                        'Balance carried from card setup',
                        hidden
                            ? MoneyFormatter.hiddenMask
                            : MoneyFormatter.magnitude(statement.opening),
                        AppColors.textTertiary),
                  ],
                  const SizedBox(height: 11),
                  _line(
                      'Paid',
                      hidden
                          ? MoneyFormatter.hiddenMask
                          : '− ${MoneyFormatter.magnitude(statement.paid)}',
                      AppColors.green),
                  const SizedBox(height: 11),
                  const Divider(height: 1),
                  const SizedBox(height: 11),
                  Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                    Text('Remaining', style: AppType.sans(13.5, weight: FontWeight.w600)),
                    Text(hidden ? MoneyFormatter.hiddenMask : MoneyFormatter.magnitude(statement.remaining),
                        style: AppType.sans(19, weight: FontWeight.w600, color: AppColors.terracotta, numeric: true)),
                  ]),
                  const SizedBox(height: 8),
                  Text('Payments reduce the remaining amount; refunds reduce the balance but are not treated as a payment.',
                      style: AppType.sans(11, height: 1.5, color: AppColors.textTertiary)),
                ]),
              ),
            ),
            const SizedBox(height: 14),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: Insets.xl),
              child: Row(children: [
                Expanded(
                  child: _Action(
                    label: 'Record payment',
                    green: true,
                    onTap: () => showRecordPaymentSheet(context, cardAccountId: statement.cardAccountId),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: BusyButton(
                    label: 'Mark as paid',
                    outline: true,
                    fontSize: 13,
                    onTap: () async {
                      final ok = await showLedgerConfirm(
                        context,
                        title: 'Mark statement as paid?',
                        body:
                            'The statement will show as paid, but no money moves and no account balance changes — ${MoneyFormatter.magnitude(statement.remaining)} will stay in your account. Record a transfer instead if you actually paid it.',
                        confirmLabel: 'Mark paid',
                        destructive: false,
                      );
                      if (!ok || !context.mounted) return;
                      final writer = ref.read(statementWriterProvider);
                      if (writer == null) {
                        _snack(context, "Not signed in — can't update.");
                        return;
                      }
                      try {
                        await writer.markPaid(statement.id);
                        if (context.mounted) _snack(context, 'Statement marked as paid');
                      } catch (_) {
                        if (context.mounted) {
                          _snack(context, "Couldn't update the statement — nothing changed.");
                        }
                      }
                    },
                  ),
                ),
              ]),
            ),
            const SizedBox(height: 22),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: Insets.xl),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                SectionHeader('Included transactions · ${included.length}'),
                if (included.isEmpty)
                  SurfaceCard(
                    padding: const EdgeInsets.all(18),
                    child: Center(
                        child: Text('No transactions in this cycle.',
                            style: AppType.sans(12.5, color: AppColors.textTertiary))),
                  )
                else
                  SurfaceCard(
                    clip: true,
                    padding: EdgeInsets.zero,
                    child: Column(children: [
                      for (var i = 0; i < included.length; i++)
                        TransactionRow(
                          included[i],
                          hidden: hidden,
                          split: splits[included[i].sharedExpenseId],
                          flag: transactionFlag(included[i],
                              split: splits[included[i].sharedExpenseId]),
                          meta: transactionMeta(
                              included[i], repo.tagById(included[i].tagId)?.name,
                              split: splits[included[i].sharedExpenseId]),
                          divider: i < included.length - 1,
                        ),
                    ]),
                  ),
                const SizedBox(height: 10),
                Text('A transaction in a generated statement keeps its amount and account — record an adjustment on the current cycle instead. Categories can still be changed from the transaction.',
                    style: AppType.sans(11, height: 1.5, color: AppColors.textTertiary)),
              ]),
            ),
          ],
        ),
      ),
    );
  }

  static void _snack(BuildContext context, String msg) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg, style: AppType.sans(13, color: AppColors.textOnInk)),
        backgroundColor: AppColors.inkCard,
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  Widget _line(String k, String v, Color color) => Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Flexible(child: Text(k, style: AppType.sans(13, color: AppColors.textSecondary))),
          const SizedBox(width: 8),
          Text(v, style: AppType.sans(13.5, weight: FontWeight.w500, color: color, numeric: true)),
        ],
      );

  static (String, Color, Color) _statusChip(StatementStatus s) => switch (s) {
        StatementStatus.paid => ('Paid', AppColors.greenTintBg, AppColors.green),
        StatementStatus.partiallyPaid => ('Partially paid', AppColors.amberTintBg, AppColors.amber),
        StatementStatus.overdue => ('Overdue', AppColors.terracottaTintBg, AppColors.terracotta),
        StatementStatus.due => ('Due', AppColors.amberTintBg, AppColors.amber),
      };

  static String _d(DateTime d) {
    const m = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    return '${d.day} ${m[d.month - 1]}';
  }
}

class _Action extends StatelessWidget {
  const _Action({required this.label, required this.green, required this.onTap});
  final String label;
  final bool green;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        height: 44,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: green ? AppColors.green : AppColors.surface,
          borderRadius: BorderRadius.circular(Radii.button),
          border: green ? null : Border.all(color: AppColors.hairlineStrong),
        ),
        child: Text(label,
            style: AppType.sans(13,
                weight: FontWeight.w600,
                color: green ? const Color(0xFFEAF3EC) : AppColors.textPrimary)),
      ),
    );
  }
}
