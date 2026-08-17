import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/money/money.dart';
import '../../core/money/money_formatter.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/app_typography.dart';
import '../../data/firestore/shared_providers.dart';
import '../../data/providers.dart';
import '../../domain/enums.dart';
import '../../domain/models/account.dart';
import '../../widgets/async.dart';
import '../../widgets/common.dart';
import '../../widgets/money_text.dart';
import '../../widgets/sheets.dart';
import '../../widgets/transaction_row.dart';

/// Account details (bank/investment). The account total is always computed from
/// sub-accounts and is never directly editable. "Last updated" is prominent
/// because balances are manual, not synced. The out-flow figure separates
/// transfers so they are not read as spending.
class AccountDetailScreen extends ConsumerWidget {
  const AccountDetailScreen({super.key, required this.accountId});
  final String accountId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final repo = ref.watch(ledgerRepositoryProvider);
    final splits = ref.watch(splitRowInfoProvider);
    final hidden = ref.watch(hiddenBalanceProvider);
    final account = repo.accountById(accountId);

    if (account == null) {
      return Scaffold(
        backgroundColor: AppColors.canvas,
        body: SafeArea(
          // Until the ledger has loaded the account may simply not have arrived
          // yet — shimmer rather than assert it doesn't exist.
          child: !repo.loaded
              ? Column(crossAxisAlignment: CrossAxisAlignment.start, children: const [
                  BackHeader(label: 'Accounts'),
                  SizedBox(height: 18),
                  Padding(
                    padding: EdgeInsets.symmetric(horizontal: Insets.xl),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      ShimmerBox(width: 160, height: 20),
                      SizedBox(height: 14),
                      ShimmerBox(width: 200, height: 38),
                    ]),
                  ),
                  SizedBox(height: 26),
                  Padding(
                    padding: EdgeInsets.symmetric(horizontal: Insets.xl),
                    child: SurfaceCard(
                        clip: true, padding: EdgeInsets.zero, child: ShimmerRows(rows: 3)),
                  ),
                ])
              : Column(children: [
                  const BackHeader(label: 'Accounts'),
                  const Spacer(),
                  Text('Account not found', style: AppType.sectionTitle),
                  const Spacer(),
                ]),
        ),
      );
    }

    final subs = repo.subsOf(account.id);
    final total = repo.accountBalance(account.id);
    final accountTxns = repo.transactionsForAccount(account.id);
    final txns = accountTxns.take(4).toList();
    final isInvestment = account.type == AccountType.investment;

    // Spend in/out for the current month. Transfers and settlements move cash
    // but are not spending, so they are excluded from in/out (transfers still
    // tracked separately below). Shared expenses count only my share.
    final now = DateTime.now();
    var inMinor = 0, outMinor = 0, transferOut = 0;
    for (final t in accountTxns) {
      if (t.date.year != now.year || t.date.month != now.month) continue;
      final src = t.source?.accountId == account.id;
      final dst = t.destination?.accountId == account.id;
      switch (t.kind) {
        case TransactionKind.income:
        case TransactionKind.refund:
          if (dst) inMinor += t.amountMinor;
        case TransactionKind.expense:
          if (src) outMinor += t.analyticsMinor;
        case TransactionKind.transfer:
          if (dst) inMinor += t.amountMinor;
          if (src) {
            outMinor += t.amountMinor;
            transferOut += t.amountMinor;
          }
        case TransactionKind.settlement:
        case TransactionKind.adjustment:
          break;
      }
    }

    return Scaffold(
      backgroundColor: AppColors.canvas,
      body: SafeArea(
        bottom: false,
        child: ListView(
          padding: const EdgeInsets.only(bottom: 116),
          children: [
            BackHeader(
                label: 'Accounts',
                trailing: 'Edit',
                onTrailingTap: () => context.push('/account/${account.id}/edit')),
            const SizedBox(height: 18),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: Insets.xl),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  GlyphBadge(glyph: account.initial, tone: account.colorTone, size: 44, fontSize: 16),
                  const SizedBox(width: 13),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(account.name, style: AppType.sans(18, weight: FontWeight.w600, height: 1.2)),
                      const SizedBox(height: 2),
                      Text(
                          '${account.type.label} · ${subs.length} sub-account${subs.length == 1 ? '' : 's'}'
                          '${account.includeInNetWorth ? ' · in net worth' : ''}',
                          style: AppType.rowMeta),
                    ]),
                  ),
                ]),
                const SizedBox(height: 18),
                MoneyText(total,
                    serif: true, serifSize: 40, hidden: hidden, semanticPrefix: '${account.name} total'),
                const SizedBox(height: 6),
                Text(
                    isInvestment
                        ? 'Manually entered, not a live market value'
                        : 'Balances are entered manually, not bank-synced',
                    style: AppType.sans(11.5, color: AppColors.textTertiary)),
                const SizedBox(height: 16),
                Row(children: [
                  Expanded(
                    child: _ActionButton(
                      label: 'Update balance',
                      dark: true,
                      onTap: () => context.push('/balance', extra: subs.isNotEmpty ? subs.first.id : null),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: _ActionButton(
                      label: 'Add transaction',
                      dark: false,
                      onTap: () => context.push('/add'),
                    ),
                  ),
                ]),
              ]),
            ),
            const SizedBox(height: 26),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: Insets.xl),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                SectionHeader('Sub-accounts',
                    trailing: 'Manage',
                    onTrailingTap: () => context.push('/account/${account.id}/edit')),
                SurfaceCard(
                  clip: true,
                  padding: EdgeInsets.zero,
                  child: Column(children: [
                    for (final (i, s) in subs.indexed)
                      _SubRow(
                        sub: s,
                        hidden: hidden,
                        divider: i < subs.length - 1,
                        onTap: () => context.push('/balance', extra: s.id),
                      ),
                  ]),
                ),
              ]),
            ),
            const SizedBox(height: 24),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: Insets.xl),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                SectionHeader('This month at ${account.name.split(' ').first}'),
                Row(children: [
                  Expanded(
                      child: _InOut(
                          label: 'IN',
                          value: '+${MoneyFormatter.magnitude(Money(inMinor))}',
                          color: AppColors.green)),
                  const SizedBox(width: 9),
                  Expanded(
                      child: _InOut(
                          label: 'OUT',
                          value: '−${MoneyFormatter.magnitude(Money(outMinor))}',
                          color: AppColors.terracotta)),
                ]),
                if (transferOut > 0) ...[
                  const SizedBox(height: 9),
                  Text(
                      'Out includes ${MoneyFormatter.magnitude(Money(transferOut))} of transfers, '
                      'which are excluded from spending analytics.',
                      style: AppType.sans(11, height: 1.5, color: AppColors.textTertiary)),
                ],
              ]),
            ),
            const SizedBox(height: 24),
            if (txns.isNotEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: Insets.xl),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  const SectionHeader('Recent activity'),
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

class _SubRow extends StatelessWidget {
  const _SubRow({required this.sub, required this.hidden, this.divider = true, this.onTap});
  final SubAccount sub;
  final bool hidden;
  final bool divider;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
        decoration: divider
            ? const BoxDecoration(border: Border(bottom: BorderSide(color: AppColors.hairline)))
            : null,
        child: Row(children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(sub.name, style: AppType.rowTitle),
              if (sub.metaLine != null) ...[
                const SizedBox(height: 2),
                Text(sub.metaLine!, style: AppType.rowMeta),
              ],
            ]),
          ),
          MoneyText(sub.balance,
              hidden: hidden, style: AppType.sans(14, weight: FontWeight.w600, numeric: true)),
          const SizedBox(width: 9),
          const Text('›', style: TextStyle(fontSize: 16, color: Color(0xFFC6C9BE))),
        ]),
      ),
    );
  }
}

class _ActionButton extends StatelessWidget {
  const _ActionButton({required this.label, required this.dark, this.onTap});
  final String label;
  final bool dark;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        height: 42,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: dark ? AppColors.inkCard : AppColors.surface,
          borderRadius: BorderRadius.circular(Radii.button),
          border: dark ? null : Border.all(color: AppColors.hairlineStrong),
        ),
        child: Text(label,
            style: AppType.sans(13,
                weight: FontWeight.w600, color: dark ? AppColors.textOnInk : AppColors.textPrimary)),
      ),
    );
  }
}

class _InOut extends StatelessWidget {
  const _InOut({required this.label, required this.value, required this.color});
  final String label;
  final String value;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return SurfaceCard(
      radius: Radii.field,
      padding: const EdgeInsets.all(13),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(label,
            style: AppType.sans(10.5,
                weight: FontWeight.w500, color: AppColors.textTertiary, letterSpacing: .5)),
        const SizedBox(height: 5),
        Text(value, style: AppType.sans(15, weight: FontWeight.w600, color: color, numeric: true)),
      ]),
    );
  }
}
