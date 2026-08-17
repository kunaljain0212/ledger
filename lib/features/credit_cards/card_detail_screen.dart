import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/money/money.dart';
import '../../core/money/money_formatter.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/app_typography.dart';
import '../../data/ledger_repository.dart';
import '../../data/firestore/shared_providers.dart';
import '../../data/providers.dart';
import '../../domain/enums.dart';
import '../../domain/models/account.dart';
import '../../domain/models/card_statement.dart';
import '../../widgets/async.dart';
import '../../widgets/common.dart';
import '../../widgets/sheets.dart';
import '../../widgets/transaction_row.dart';
import 'record_payment_sheet.dart';

/// Credit card details — derived entirely from the card account, its
/// transactions and its statements. Outstanding, available credit and limit are
/// always shown together (available = limit − outstanding).
class CardDetailScreen extends ConsumerWidget {
  const CardDetailScreen({super.key, this.accountId});
  final String? accountId;

  Account? _card(LedgerRepository repo) {
    if (accountId != null) return repo.accountById(accountId!);
    return repo.accounts.where((a) => a.isCard).firstOrNull;
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final repo = ref.watch(ledgerRepositoryProvider);
    final splits = ref.watch(splitRowInfoProvider);
    final hidden = ref.watch(hiddenBalanceProvider);
    final card = _card(repo);

    if (card == null) {
      return Scaffold(
        backgroundColor: AppColors.canvas,
        body: SafeArea(
          // Before the ledger loads the card simply isn't there yet — shimmer
          // the hero instead of reporting it missing.
          child: !repo.loaded
              ? Column(children: [
                  const BackHeader(label: 'Accounts'),
                  const SizedBox(height: 16),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: Insets.xl),
                    child: Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(18),
                      decoration: BoxDecoration(
                          color: AppColors.inkCard,
                          borderRadius: BorderRadius.circular(Radii.heroCard)),
                      child: const Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        ShimmerBox(width: 120, height: 14, onInk: true),
                        SizedBox(height: 18),
                        ShimmerBox(width: 90, height: 10, onInk: true),
                        SizedBox(height: 8),
                        ShimmerBox(width: 170, height: 34, onInk: true),
                        SizedBox(height: 16),
                        ShimmerBox(width: double.infinity, height: 7, onInk: true),
                      ]),
                    ),
                  ),
                ])
              : Column(children: [
                  const BackHeader(label: 'Accounts'),
                  const SizedBox(height: 48),
                  Text('Card not found', style: AppType.sans(15, weight: FontWeight.w600)),
                  const SizedBox(height: 6),
                  Text('It may have been archived or deleted.',
                      style: AppType.sans(12.5, color: AppColors.textTertiary)),
                ]),
        ),
      );
    }

    final outstanding = repo.accountBalance(card.id).minorUnits.abs();
    final limit = card.card?.limitMinor ?? 0;
    final available = limit - outstanding;
    final util = limit == 0 ? 0.0 : outstanding / limit;
    final txns = repo.transactionsForAccount(card.id).take(6).toList();
    final statements = repo.statementsForCard(card.id);
    final due = statements.where((s) => s.status() != StatementStatus.paid).firstOrNull;

    return Scaffold(
      backgroundColor: AppColors.canvas,
      body: SafeArea(
        bottom: false,
        child: ListView(
          padding: const EdgeInsets.only(bottom: 116),
          children: [
            BackHeader(
                label: 'Accounts',
                trailing: 'Edit card',
                onTrailingTap: () => context.push('/account/${card.id}/edit')),
            const SizedBox(height: 16),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: Insets.xl),
              child: _CardHero(
                  card: card,
                  outstanding: outstanding,
                  limit: limit,
                  available: available,
                  util: util,
                  statementStatus: due?.status(),
                  hidden: hidden),
            ),
            const SizedBox(height: 14),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: Insets.xl),
              child: Row(children: [
                Expanded(
                    child: _CardAction(
                        label: 'Record payment',
                        green: true,
                        onTap: () => showRecordPaymentSheet(context, cardAccountId: card.id))),
                const SizedBox(width: 8),
                Expanded(
                    child: _CardAction(
                        label: 'Statements',
                        green: false,
                        onTap: () => context.push('/statements', extra: card.id))),
              ]),
            ),
            if (due != null) ...[
              const SizedBox(height: 22),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: Insets.xl),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  SectionHeader('Statement due now',
                      trailing: 'Details →', onTrailingTap: () => context.push('/statement', extra: due.id)),
                  GestureDetector(
                    onTap: () => context.push('/statement', extra: due.id),
                    child: _DueStatementCard(statement: due, hidden: hidden),
                  ),
                ]),
              ),
            ],
            const SizedBox(height: 22),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: Insets.xl),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                const SectionHeader('Card transactions'),
                if (txns.isEmpty)
                  SurfaceCard(
                    padding: const EdgeInsets.all(18),
                    child: Center(
                        child: Text('No transactions on this card yet.',
                            style: AppType.sans(12.5, color: AppColors.textTertiary))),
                  )
                else
                  SurfaceCard(
                    clip: true,
                    padding: EdgeInsets.zero,
                    child: Column(children: [
                      for (var i = 0; i < txns.length; i++)
                        TransactionRow(
                          txns[i],
                          hidden: hidden,
                          split: splits[txns[i].sharedExpenseId],
                          flag: transactionFlag(txns[i],
                              split: splits[txns[i].sharedExpenseId]),
                          meta: transactionMeta(
                              txns[i], repo.tagById(txns[i].tagId)?.name,
                              split: splits[txns[i].sharedExpenseId]),
                          onTap: () => context.push('/txn/${txns[i].id}'),
                          divider: i < txns.length - 1,
                        ),
                    ]),
                  ),
              ]),
            ),
          ],
        ),
      ),
    );
  }
}

class _CardHero extends StatelessWidget {
  const _CardHero(
      {required this.card,
      required this.outstanding,
      required this.limit,
      required this.available,
      required this.util,
      required this.statementStatus,
      required this.hidden});
  final Account card;
  final int outstanding;
  final int limit;
  final int available;
  final double util;

  /// Status of the current open statement, or null when nothing is open.
  final StatementStatus? statementStatus;
  final bool hidden;

  /// Chip label + palette derived from the real statement status.
  (String, Color, Color) get _chip => switch (statementStatus) {
        StatementStatus.overdue => (
            'Overdue',
            AppColors.terracottaOnInk.withValues(alpha: .18),
            AppColors.terracottaOnInk
          ),
        StatementStatus.partiallyPaid => ('Partially paid', AppColors.amberTintBg, AppColors.amber),
        StatementStatus.due => ('Bill due', AppColors.amberTintBg, AppColors.amber),
        StatementStatus.paid || null => (
            'Active',
            AppColors.greenOnInk.withValues(alpha: .18),
            AppColors.greenOnInk
          ),
      };

  @override
  Widget build(BuildContext context) {
    final chip = _chip;
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(color: AppColors.inkCard, borderRadius: BorderRadius.circular(Radii.heroCard)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(card.name,
                  style: AppType.sans(14.5, weight: FontWeight.w600, color: AppColors.textOnInk)),
              if (card.card?.last4 != null) ...[
                const SizedBox(height: 3),
                Text('•••• ${card.card!.last4}${card.card?.nickname != null ? ' · ${card.card!.nickname}' : ''}',
                    style: AppType.sans(11.5, color: AppColors.textOnInk.withValues(alpha: .5), numeric: true)),
              ],
            ]),
          ),
          StatusChip(chip.$1, bg: chip.$2, fg: chip.$3),
        ]),
        const SizedBox(height: 18),
        Text('OUTSTANDING',
            style: AppType.sans(10.5,
                weight: FontWeight.w500,
                color: AppColors.textOnInk.withValues(alpha: .5),
                letterSpacing: .6)),
        const SizedBox(height: 4),
        Text(hidden ? '••••••' : MoneyFormatter.magnitude(Money(outstanding)),
            style: AppType.serif(38, color: AppColors.textOnInk)),
        const SizedBox(height: 16),
        ClipRRect(
          borderRadius: BorderRadius.circular(4),
          child: LinearProgressIndicator(
            value: util.clamp(0, 1),
            minHeight: 7,
            backgroundColor: Colors.white.withValues(alpha: .14),
            color: util > .5 ? AppColors.terracottaOnInk : AppColors.amber,
          ),
        ),
        const SizedBox(height: 8),
        Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
          Flexible(
            child: Text('${(util * 100).round()}% utilised · limit ${MoneyFormatter.magnitude(Money(limit))}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppType.sans(11.5, color: AppColors.textOnInk.withValues(alpha: .6), numeric: true)),
          ),
          const SizedBox(width: 8),
          Text('${MoneyFormatter.magnitude(Money(available))} available',
              style: AppType.sans(11.5, weight: FontWeight.w600, color: AppColors.greenOnInk, numeric: true)),
        ]),
      ]),
    );
  }
}

class _DueStatementCard extends StatelessWidget {
  const _DueStatementCard({required this.statement, required this.hidden});
  final CardStatement statement;
  final bool hidden;

  @override
  Widget build(BuildContext context) {
    final status = statement.status();
    final chip = _statusChip(status);
    return SurfaceCard(
      padding: const EdgeInsets.all(15),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(_period(statement), style: AppType.sans(13.5, weight: FontWeight.w600)),
              const SizedBox(height: 3),
              Text(statement.dueDate == null
                  ? 'No due date set'
                  : 'Due ${_d(statement.dueDate!)}', style: AppType.rowMeta),
            ]),
          ),
          const SizedBox(width: 10),
          StatusChip(chip.$1, bg: chip.$2, fg: chip.$3),
        ]),
        const SizedBox(height: 14),
        Row(children: [
          Expanded(child: _stat('Statement', statement.statement, AppColors.textPrimary)),
          Expanded(child: _stat('Paid', statement.paid, AppColors.green)),
          Expanded(child: _stat('Remaining', statement.remaining, AppColors.terracotta)),
        ]),
      ]),
    );
  }

  Widget _stat(String label, Money m, Color color) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: AppType.sans(10.5, weight: FontWeight.w500, color: AppColors.textTertiary)),
          const SizedBox(height: 3),
          Text(hidden ? MoneyFormatter.hiddenMask : MoneyFormatter.magnitude(m),
              style: AppType.sans(14, weight: FontWeight.w600, color: color, numeric: true)),
        ],
      );

  static (String, Color, Color) _statusChip(StatementStatus s) => switch (s) {
        StatementStatus.paid => ('Paid', AppColors.greenTintBg, AppColors.green),
        StatementStatus.partiallyPaid => ('Partially paid', AppColors.amberTintBg, AppColors.amber),
        StatementStatus.overdue => ('Overdue', AppColors.terracottaTintBg, AppColors.terracotta),
        StatementStatus.due => ('Due', AppColors.amberTintBg, AppColors.amber),
      };

  static String _period(CardStatement s) => '${_d(s.periodStart)} – ${_d(s.periodEnd)}';
  static String _d(DateTime d) {
    const m = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    return '${d.day} ${m[d.month - 1]}';
  }
}

class _CardAction extends StatelessWidget {
  const _CardAction({required this.label, required this.green, required this.onTap});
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
