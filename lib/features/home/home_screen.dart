import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/app_typography.dart';
import '../../core/money/money.dart';
import '../../core/money/money_formatter.dart';
import '../../data/firestore/firebase_providers.dart';
import '../../data/firestore/shared_providers.dart';
import '../../data/ledger_repository.dart';
import '../../data/providers.dart';
import '../../domain/enums.dart';
import '../../domain/shared/balance_math.dart';
import '../../domain/shared/shared_models.dart';
import '../../domain/models/account.dart';
import '../../domain/models/ledger_transaction.dart';
import '../../domain/models/recurring_rule.dart';
import '../transactions/transactions_screen.dart';
import '../../widgets/async.dart';
import '../../widgets/common.dart';
import '../../widgets/money_text.dart';
import '../../widgets/transaction_row.dart';

/// Home dashboard — "where do I stand": net worth first, then flow, accounts,
/// obligations, activity.
class HomeScreen extends ConsumerWidget {
  const HomeScreen({
    super.key,
    this.onOpenAccounts,
    this.onOpenCreditCards,
    this.onOpenStats,
    this.onOpenActivity,
  });

  final VoidCallback? onOpenAccounts;
  final VoidCallback? onOpenCreditCards;
  final VoidCallback? onOpenStats;
  final ValueChanged<ActivityViewRequest>? onOpenActivity;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final repo = ref.watch(ledgerRepositoryProvider);
    final summary = ref.watch(summaryProvider);
    final hidden = ref.watch(hiddenBalanceProvider);
    final recent = repo.transactions.take(4).toList();

    return SafeArea(
      bottom: false,
      child: RefreshIndicator(
        color: AppColors.green,
        // Balances stream live from Firestore, so a pull re-runs what does not
        // stream: due recurring/statement generation and the shared pull.
        onRefresh: () async {
          await ref.read(catchupRunnerProvider).run();
          if (ref.read(sharedUserProvider) != null) {
            await refreshSharedLedger(ref);
          }
        },
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.only(bottom: 116),
          children: [
            _Header(
              hidden: hidden,
              onToggleHidden: () => ref.read(hiddenBalanceProvider.notifier).toggle(),
              onMore: () => context.push('/more'),
            ),
            // Until the ledger has loaded every figure is shimmered in place,
            // so no number ever appears to change on its own once it lands.
            if (!repo.loaded)
              const _HomeSkeleton()
            else ...[
              const SizedBox(height: Insets.lg),
              // Without accounts there is no net worth to show — say so
              // instead of presenting an unknown as a verified zero.
              if (repo.accounts.isEmpty)
                const _NetWorthUnset()
              else
                _NetWorthCard(
                  summary: summary,
                  hidden: hidden,
                  onAssets: onOpenAccounts,
                  onCardDebt: onOpenCreditCards,
                ),
              if (_overdue(repo) case final ov?) ...[
                const SizedBox(height: Insets.md),
                _OverdueBanner(
                    info: ov, hidden: hidden, onTap: () => context.push('/card', extra: ov.cardId)),
              ],
              const SizedBox(height: Insets.section),
              if (repo.transactions.isEmpty)
                const _FirstTransaction()
              else
                _ThisMonth(
                  summary: summary,
                  hidden: hidden,
                  onStats: onOpenStats,
                  onIncome: () => onOpenActivity?.call(
                      const ActivityViewRequest(kindFilter: 'Income')),
                  onSpending: () => onOpenActivity?.call(
                      const ActivityViewRequest(kindFilter: 'Expenses')),
                ),
              const _FriendsCard(),
              if (repo.accounts.isNotEmpty) ...[
                const SizedBox(height: Insets.section),
                _AccountsPreview(repo: repo, hidden: hidden, onSeeAll: onOpenAccounts),
              ],
              if (_upcoming(repo).isNotEmpty) ...[
                const SizedBox(height: Insets.section),
                _ComingUp(repo: repo, items: _upcoming(repo), hidden: hidden),
              ],
              if (recent.isNotEmpty) ...[
                const SizedBox(height: Insets.section),
                _Recent(
                  repo: repo,
                  hidden: hidden,
                  transactions: recent,
                  onHistory: () => onOpenActivity?.call(const ActivityViewRequest()),
                ),
              ],
            ],
          ],
        ),
      ),
    );
  }
}

/// Net-worth slot before any account exists: an invitation, never a ₹0.
class _NetWorthUnset extends StatelessWidget {
  const _NetWorthUnset();

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: Insets.xl),
      child: Container(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 18),
        decoration: BoxDecoration(
          color: AppColors.inkCard,
          borderRadius: BorderRadius.circular(Radii.heroCard),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'NET WORTH',
              style: AppType.sans(
                11.5,
                weight: FontWeight.w500,
                color: AppColors.textOnInk.withValues(alpha: .55),
                letterSpacing: .7,
              ),
            ),
            const SizedBox(height: 9),
            Text(
              'Not set up yet',
              style: AppType.serif(32, color: AppColors.textOnInk),
            ),
            const SizedBox(height: 8),
            Text(
              'Add what you hold — bank, cash, investments, cards — and Ledger '
              'shows what you own, from your own numbers.',
              style: AppType.sans(
                12.5,
                height: 1.5,
                color: AppColors.textOnInk.withValues(alpha: .6),
              ),
            ),
            const SizedBox(height: 14),
            TextButton(
              onPressed: () => context.push('/onboarding'),
              style: TextButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 14),
                minimumSize: const Size(0, 44),
                backgroundColor: AppColors.textOnInk.withValues(alpha: .1),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(Radii.button),
                ),
              ),
              child: Text(
                'Add an account',
                style: AppType.sans(
                  13.5,
                  weight: FontWeight.w600,
                  color: AppColors.textOnInk,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Empty dashboard: points at the one next useful action, and makes the other
/// features discoverable without asking anything of the user.
class _FirstTransaction extends StatelessWidget {
  const _FirstTransaction();

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: Insets.xl),
      child: SurfaceCard(
        padding: const EdgeInsets.fromLTRB(18, 20, 18, 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Semantics(
              header: true,
              child: Text(
                'Your financial picture starts here.',
                style: AppType.serif(24, height: 1.2),
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'Add your first transaction to begin understanding where your '
              'money goes.',
              style: AppType.sans(
                13.5,
                height: 1.5,
                color: AppColors.textSecondary,
              ),
            ),
            const SizedBox(height: 16),
            BusyButton(
              label: 'Add your first transaction',
              height: 48,
              fontSize: 14.5,
              color: AppColors.green,
              onTap: () async => context.push('/add'),
            ),
            const SizedBox(height: 6),
            TextButton(
              onPressed: () => context.push('/friends'),
              style: TextButton.styleFrom(
                minimumSize: const Size.fromHeight(44),
              ),
              child: Text(
                'Split expenses with friends →',
                style: AppType.sans(
                  13,
                  weight: FontWeight.w600,
                  color: AppColors.textSecondary,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Home while the ledger loads: the real layout with every number replaced by a
/// shimmer of the same shape. Quick actions are static, so they stay live.
class _HomeSkeleton extends StatelessWidget {
  const _HomeSkeleton();

  @override
  Widget build(BuildContext context) {
    return Column(children: [
      const SizedBox(height: Insets.lg),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: Insets.xl),
        child: Container(
          padding: const EdgeInsets.fromLTRB(20, 20, 20, 18),
          decoration: BoxDecoration(
            color: AppColors.inkCard,
            borderRadius: BorderRadius.circular(Radii.heroCard),
          ),
          child: const Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            ShimmerBox(width: 92, height: 12, onInk: true),
            SizedBox(height: 13),
            ShimmerBox(width: 200, height: 40, onInk: true),
            SizedBox(height: 14),
            ShimmerBox(width: 168, height: 16, onInk: true),
            SizedBox(height: 18),
            Row(children: [
              Expanded(
                  child: ShimmerBox(
                      width: double.infinity, height: 58, radius: 13, onInk: true)),
              SizedBox(width: 10),
              Expanded(
                  child: ShimmerBox(
                      width: double.infinity, height: 58, radius: 13, onInk: true)),
            ]),
          ]),
        ),
      ),
      const SizedBox(height: Insets.section),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: Insets.xl),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const SectionHeader('This month'),
          const SurfaceCard(
            padding: EdgeInsets.all(16),
            child: Column(children: [
              Row(children: [
                Expanded(
                    child: Padding(
                  padding: EdgeInsets.symmetric(horizontal: 12),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    ShimmerBox(width: 62, height: 11),
                    SizedBox(height: 7),
                    ShimmerBox(width: 96, height: 18),
                  ]),
                )),
                Expanded(
                    child: Padding(
                  padding: EdgeInsets.symmetric(horizontal: 12),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    ShimmerBox(width: 62, height: 11),
                    SizedBox(height: 7),
                    ShimmerBox(width: 96, height: 18),
                  ]),
                )),
              ]),
              SizedBox(height: 14),
              ShimmerBox(width: double.infinity, height: 9, radius: 5),
              SizedBox(height: 11),
              Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                ShimmerBox(width: 104, height: 12),
                ShimmerBox(width: 104, height: 12),
              ]),
            ]),
          ),
          const SizedBox(height: Insets.section),
          const SectionHeader('Accounts'),
          const SurfaceCard(clip: true, padding: EdgeInsets.zero, child: ShimmerRows()),
          const SizedBox(height: Insets.section),
          const SectionHeader('Recent'),
          const SurfaceCard(
              clip: true, padding: EdgeInsets.zero, child: ShimmerRows(rows: 4)),
        ]),
      ),
    ]);
  }
}

class _Header extends StatelessWidget {
  const _Header({required this.hidden, required this.onToggleHidden, this.onMore});
  final bool hidden;
  final VoidCallback onToggleHidden;
  final VoidCallback? onMore;

  static const _weekdays = [
    'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'
  ];
  static const _months = [
    'January', 'February', 'March', 'April', 'May', 'June',
    'July', 'August', 'September', 'October', 'November', 'December'
  ];

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final greeting = now.hour < 12
        ? 'Good morning'
        : (now.hour < 17 ? 'Good afternoon' : 'Good evening');
    return Padding(
      padding: const EdgeInsets.fromLTRB(Insets.xl, 0, Insets.xl, 4),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('${_weekdays[now.weekday - 1]}, ${now.day} ${_months[now.month - 1]}',
                    style: AppType.sans(12,
                        weight: FontWeight.w500, color: AppColors.textTertiary)),
                const SizedBox(height: 3),
                Text(greeting,
                    style: AppType.sans(19, weight: FontWeight.w600, height: 1.3)),
              ],
            ),
          ),
          _IconSquare(
            tooltip: hidden ? 'Show amounts' : 'Hide amounts',
            onTap: onToggleHidden,
            icon: hidden ? Icons.visibility_off_outlined : Icons.visibility_outlined,
          ),
          const SizedBox(width: 8),
          _IconSquare(icon: Icons.more_horiz, onTap: onMore),
        ],
      ),
    );
  }
}

class _IconSquare extends StatelessWidget {
  const _IconSquare({required this.icon, this.onTap, this.tooltip});
  final IconData icon;
  final VoidCallback? onTap;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final w = GestureDetector(
      onTap: onTap,
      child: Container(
        width: 38,
        height: 38,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: AppColors.surface,
          borderRadius: BorderRadius.circular(Radii.badge),
          border: Border.all(color: AppColors.hairline),
        ),
        child: Icon(icon, size: 18, color: AppColors.neutralFg),
      ),
    );
    return tooltip == null ? w : Tooltip(message: tooltip!, child: w);
  }
}

class _NetWorthCard extends StatelessWidget {
  const _NetWorthCard({
    required this.summary,
    required this.hidden,
    this.onAssets,
    this.onCardDebt,
  });
  final NetWorthSummary summary;
  final bool hidden;
  final VoidCallback? onAssets;
  final VoidCallback? onCardDebt;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: Insets.xl),
      child: Container(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 18),
        decoration: BoxDecoration(
          color: AppColors.inkCard,
          borderRadius: BorderRadius.circular(Radii.heroCard),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(children: [
              Text('NET WORTH',
                  style: AppType.sans(11.5,
                      weight: FontWeight.w500,
                      color: AppColors.textOnInk.withValues(alpha: .55),
                      letterSpacing: .7)),
              const SizedBox(width: 6),
              Text('· manual',
                  style: AppType.sans(10,
                      color: AppColors.textOnInk.withValues(alpha: .4))),
            ]),
            const SizedBox(height: 9),
            MoneyText(summary.netWorth,
                serif: true,
                serifSize: 46,
                color: AppColors.textOnInk,
                hidden: hidden,
                semanticPrefix: 'Net worth'),
            const SizedBox(height: 8),
            Builder(builder: (context) {
              final flow = summary.cashFlow.minorUnits;
              final up = flow >= 0;
              return Row(children: [
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  decoration: BoxDecoration(
                      color: (up ? AppColors.greenSoft : AppColors.terracottaOnInk)
                          .withValues(alpha: .16),
                      borderRadius: BorderRadius.circular(7)),
                  child: Text(
                      hidden
                          ? '••••'
                          : '${up ? '▲' : '▼'} ${MoneyFormatter.withFlowSign(summary.cashFlow)}',
                      style: AppType.sans(11.5,
                          weight: FontWeight.w600,
                          color: up ? AppColors.greenOnInk : AppColors.terracottaOnInk)),
                ),
                const SizedBox(width: 7),
                Flexible(
                  child: Text('cash flow this month',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppType.sans(11.5,
                          color: AppColors.textOnInk.withValues(alpha: .5))),
                ),
              ]);
            }),
            const SizedBox(height: 18),
            Row(children: [
              Expanded(
                  child: _MiniStat(
                      label: 'ASSETS',
                      onTap: onAssets,
                      child: MoneyText(summary.assets,
                          hidden: hidden,
                          color: AppColors.textOnInk,
                          style: AppType.sans(16, weight: FontWeight.w600, numeric: true)))),
              const SizedBox(width: 10),
              Expanded(
                  child: _MiniStat(
                      label: 'CARD DEBT',
                      onTap: onCardDebt,
                      child: MoneyText(-summary.liabilities,
                          hidden: hidden,
                          color: AppColors.terracottaOnInk,
                          style: AppType.sans(16, weight: FontWeight.w600, numeric: true)))),
            ]),
          ],
        ),
      ),
    );
  }
}

class _MiniStat extends StatelessWidget {
  const _MiniStat({required this.label, required this.child, this.onTap});
  final String label;
  final Widget child;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(13),
      child: Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
      decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: .06),
          borderRadius: BorderRadius.circular(13)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(label,
            style: AppType.sans(10.5,
                weight: FontWeight.w500,
                color: AppColors.textOnInk.withValues(alpha: .5),
                letterSpacing: .5)),
        const SizedBox(height: 6),
        child,
      ]),
      ),
    );
  }
}

/// A real overdue credit-card statement surfaced on Home.
class _OverdueInfo {
  const _OverdueInfo({
    required this.cardId,
    required this.cardName,
    required this.remainingMinor,
    required this.dueDate,
    required this.daysOverdue,
  });
  final String cardId;
  final String cardName;
  final int remainingMinor;
  final DateTime dueDate;
  final int daysOverdue;
}

/// The most significant overdue statement (largest remaining), or null when
/// nothing is overdue. Overdue is derived from each statement's due date.
_OverdueInfo? _overdue(LedgerRepository repo) {
  final now = DateTime.now();
  _OverdueInfo? worst;
  for (final s in repo.statements) {
    if (s.status(now: now) != StatementStatus.overdue) continue;
    final due = s.dueDate;
    if (due == null) continue;
    final info = _OverdueInfo(
      cardId: s.cardAccountId,
      cardName: repo.accountById(s.cardAccountId)?.name ?? 'Card',
      remainingMinor: s.remaining.minorUnits,
      dueDate: due,
      daysOverdue: now.difference(due).inDays,
    );
    if (worst == null || info.remainingMinor > worst.remainingMinor) worst = info;
  }
  return worst;
}

class _OverdueBanner extends StatelessWidget {
  const _OverdueBanner({required this.info, required this.hidden, this.onTap});
  final _OverdueInfo info;
  final bool hidden;
  final VoidCallback? onTap;

  static String _d(DateTime d) {
    const m = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    return '${d.day} ${m[d.month - 1]}';
  }

  @override
  Widget build(BuildContext context) {
    final days = info.daysOverdue;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: Insets.xl),
      child: GestureDetector(
        onTap: onTap,
        child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
        decoration: BoxDecoration(
          color: AppColors.terracottaTintBg,
          borderRadius: BorderRadius.circular(Radii.field),
          border: Border.all(color: AppColors.terracotta.withValues(alpha: .22)),
        ),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Icon(Icons.error_outline, size: 18, color: AppColors.terracotta),
          const SizedBox(width: 11),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('${info.cardName} statement overdue by $days day${days == 1 ? '' : 's'}',
                  style: AppType.sans(13,
                      weight: FontWeight.w600, color: AppColors.terracottaText)),
              const SizedBox(height: 2),
              Text('${hidden ? MoneyFormatter.hiddenMask : MoneyFormatter.magnitude(Money(info.remainingMinor))} was due on ${_d(info.dueDate)} · tap to record a payment',
                  style: AppType.sans(12, color: const Color(0xFF96574A), numeric: true)),
            ]),
          ),
        ]),
        ),
      ),
    );
  }
}

class _ThisMonth extends StatelessWidget {
  const _ThisMonth({
    required this.summary,
    required this.hidden,
    this.onStats,
    this.onIncome,
    this.onSpending,
  });
  final NetWorthSummary summary;
  final bool hidden;
  final VoidCallback? onStats;
  final VoidCallback? onIncome;
  final VoidCallback? onSpending;

  @override
  Widget build(BuildContext context) {
    final inc = summary.monthIncome.minorUnits;
    final spd = summary.monthSpending.minorUnits;
    final total = (inc + spd) == 0 ? 1 : (inc + spd);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: Insets.xl),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        SectionHeader('This month', trailing: 'Statistics →', onTrailingTap: onStats),
        SurfaceCard(
          padding: const EdgeInsets.all(16),
          child: Column(children: [
            Row(children: [
              Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    child: _Flow(
                      dot: AppColors.green,
                      label: 'Income',
                      onTap: onIncome,
                      child: MoneyText(summary.monthIncome,
                          hidden: hidden,
                          style: AppType.sans(17, weight: FontWeight.w600, numeric: true))),
                  )),
              Container(width: 1, height: 34, color: AppColors.hairline),
              Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    child: _Flow(
                      dot: AppColors.terracotta,
                      label: 'Spending',
                      onTap: onSpending,
                      child: MoneyText(summary.monthSpending,
                          hidden: hidden,
                          style: AppType.sans(17, weight: FontWeight.w600, numeric: true))),
                  )),
            ]),
            const SizedBox(height: 14),
            ClipRRect(
              borderRadius: BorderRadius.circular(5),
              child: Row(children: [
                Expanded(
                    flex: (inc / total * 1000).round().clamp(1, 1000),
                    child: Container(height: 9, color: AppColors.green)),
                Expanded(
                    flex: (spd / total * 1000).round().clamp(1, 1000),
                    child: Container(height: 9, color: AppColors.terracottaSoft)),
              ]),
            ),
            const SizedBox(height: 9),
            Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
              Flexible(child: _kv('Savings rate ', '${summary.savingsRatePct}%')),
              const SizedBox(width: 8),
              Flexible(
                  child: _kv('Cash flow ', MoneyFormatter.withFlowSign(summary.cashFlow, hidden: hidden),
                      color: summary.cashFlow.minorUnits >= 0
                          ? AppColors.green
                          : AppColors.terracotta)),
            ]),
          ]),
        ),
      ]),
    );
  }

  Widget _kv(String k, String v, {Color? color}) => RichText(
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        text: TextSpan(style: AppType.sans(11.5, color: AppColors.textSecondary), children: [
          TextSpan(text: k),
          TextSpan(text: v, style: AppType.sans(11.5, weight: FontWeight.w600, color: color ?? AppColors.textPrimary, numeric: true)),
        ]),
      );
}

class _Flow extends StatelessWidget {
  const _Flow({required this.dot, required this.label, required this.child, this.onTap});
  final Color dot;
  final String label;
  final Widget child;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(color: dot, borderRadius: BorderRadius.circular(3))),
        const SizedBox(width: 6),
        Text(label, style: AppType.sans(11.5, weight: FontWeight.w500, color: AppColors.textSecondary)),
      ]),
      const SizedBox(height: 5),
      child,
      ]),
    );
  }
}

class _AccountsPreview extends StatelessWidget {
  const _AccountsPreview({required this.repo, required this.hidden, this.onSeeAll});
  final LedgerRepository repo;
  final bool hidden;
  final VoidCallback? onSeeAll;

  @override
  Widget build(BuildContext context) {
    final accounts = repo.accounts.take(4).toList();
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: Insets.xl),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        SectionHeader('Accounts',
            trailing: 'All ${repo.accounts.length} →', onTrailingTap: onSeeAll),
        SurfaceCard(
          clip: true,
          padding: EdgeInsets.zero,
          child: Column(children: [
            for (final (i, a) in accounts.indexed)
              _AccountRow(
                account: a,
                repo: repo,
                hidden: hidden,
                divider: i < accounts.length - 1,
              ),
          ]),
        ),
      ]),
    );
  }
}

class _AccountRow extends StatelessWidget {
  const _AccountRow(
      {required this.account, required this.repo, required this.hidden, this.divider = true});
  final Account account;
  final LedgerRepository repo;
  final bool hidden;
  final bool divider;

  @override
  Widget build(BuildContext context) {
    final subs = repo.subsOf(account.id).length;
    final bal = repo.accountBalance(account.id);
    return InkWell(
      onTap: () => account.isCard
          ? context.push('/card', extra: account.id)
          : context.push('/account/${account.id}'),
      child: Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: divider
          ? const BoxDecoration(border: Border(bottom: BorderSide(color: AppColors.hairline)))
          : null,
      child: Row(children: [
        GlyphBadge(glyph: account.initial, tone: account.colorTone),
        const SizedBox(width: 11),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(account.name,
                maxLines: 1, overflow: TextOverflow.ellipsis, style: AppType.rowTitle),
            const SizedBox(height: 2),
            Text('${account.type.label} · $subs sub-account${subs == 1 ? '' : 's'}',
                style: AppType.rowMeta),
          ]),
        ),
        MoneyText(bal.abs,
            hidden: hidden,
            color: account.isLiability ? AppColors.terracotta : AppColors.textPrimary,
            sign: SignMode.none,
            style: AppType.sans(14, weight: FontWeight.w600, numeric: true)),
      ]),
      ),
    );
  }
}

/// The next few recurring occurrences due, soonest first. Ended/paused rules and
/// past-dated occurrences are excluded; up to four are shown.
List<RecurringRule> _upcoming(LedgerRepository repo) {
  final rules = [
    for (final r in repo.recurringRules)
      if (r.state == RecurringState.enabled ||
          r.state == RecurringState.attention)
        r,
  ]..sort((a, b) => a.nextOccurrence.compareTo(b.nextOccurrence));
  return rules.take(4).toList();
}

class _ComingUp extends StatelessWidget {
  const _ComingUp({required this.repo, required this.items, required this.hidden});
  final LedgerRepository repo;
  final List<RecurringRule> items;
  final bool hidden;

  static const _months = ['JAN', 'FEB', 'MAR', 'APR', 'MAY', 'JUN', 'JUL', 'AUG', 'SEP', 'OCT', 'NOV', 'DEC'];

  static String _intervalLabel(RecurringInterval i) => switch (i) {
        RecurringInterval.daily => 'Daily',
        RecurringInterval.weekly => 'Weekly',
        RecurringInterval.monthly => 'Monthly',
        RecurringInterval.yearly => 'Yearly',
        RecurringInterval.custom => 'Custom',
      };

  String _meta(RecurringRule r) {
    final parts = <String>[_intervalLabel(r.interval)];
    parts.add(r.mode == RecurringMode.reviewBeforeAdding ? 'review before adding' : 'automatic');
    if (r.routeLabel.isNotEmpty) parts.add(r.routeLabel);
    return parts.join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: Insets.xl),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        SectionHeader('Coming up', trailing: 'All →', onTrailingTap: () => context.push('/recurring')),
        for (final (i, r) in items.indexed) ...[
          if (i != 0) const SizedBox(height: 8),
          Builder(builder: (context) {
            final attention = r.state == RecurringState.attention ||
                r.mode == RecurringMode.reviewBeforeAdding;
            final d = r.nextOccurrence;
            return GestureDetector(
              onTap: () => context.push('/recurring/edit', extra: r),
              child: SurfaceCard(
                color: attention ? AppColors.amberTintBg : AppColors.surface,
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                child: Row(children: [
                  SizedBox(
                    width: 36,
                    child: Column(children: [
                      Text(d.day.toString().padLeft(2, '0'),
                          style: AppType.sans(15, weight: FontWeight.w600)),
                      Text(_months[d.month - 1],
                          style: AppType.sans(9.5,
                              weight: FontWeight.w500,
                              color: AppColors.textTertiary,
                              letterSpacing: .6)),
                    ]),
                  ),
                  Container(width: 1, height: 34, color: AppColors.hairline),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(r.title,
                          maxLines: 1, overflow: TextOverflow.ellipsis,
                          style: AppType.sans(13, weight: FontWeight.w500)),
                      const SizedBox(height: 2),
                      Text(_meta(r),
                          maxLines: 1, overflow: TextOverflow.ellipsis, style: AppType.rowMeta),
                    ]),
                  ),
                  const SizedBox(width: 8),
                  Text(hidden ? MoneyFormatter.hiddenMask : MoneyFormatter.magnitude(r.amount),
                      style: AppType.sans(13.5, weight: FontWeight.w600, numeric: true)),
                ]),
              ),
            );
          }),
        ],
      ]),
    );
  }
}

class _Recent extends ConsumerWidget {
  const _Recent(
      {required this.repo,
      required this.hidden,
      required this.transactions,
      this.onHistory});
  final LedgerRepository repo;
  final bool hidden;
  final List<LedgerTransaction> transactions;
  final VoidCallback? onHistory;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final splits = ref.watch(splitRowInfoProvider);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: Insets.xl),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        SectionHeader('Recent', trailing: 'History →', onTrailingTap: onHistory),
        SurfaceCard(
          clip: true,
          padding: EdgeInsets.zero,
          child: Column(children: [
            for (var i = 0; i < transactions.length; i++)
              TransactionRow(
                transactions[i],
                hidden: hidden,
                onTap: () => context.push('/txn/${transactions[i].id}'),
                split: splits[transactions[i].sharedExpenseId],
                flag: transactionFlag(transactions[i],
                    split: splits[transactions[i].sharedExpenseId]),
                meta: transactionMeta(
                    transactions[i], repo.tagById(transactions[i].tagId)?.name,
                    split: splits[transactions[i].sharedExpenseId]),
                divider: i < transactions.length - 1,
              ),
          ]),
        ),
      ]),
    );
  }

}

/// Compact Home summary of shared balances (PRD §13). Pulls the shared ledger;
/// renders nothing until the user has an email + at least one friend, so it
/// never adds noise for people who don't use the feature.
class _FriendsCard extends ConsumerWidget {
  const _FriendsCard();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final me = ref.watch(sharedUserProvider);
    if (me == null) return const SizedBox.shrink();
    final async = ref.watch(sharedLedgerProvider);
    final ledger = async.valueOrNull;
    // No snapshot yet: shimmer the card rather than showing zeros that would
    // later "change" into the real balances.
    if (ledger == null) {
      return async.isLoading ? const _FriendsSkeleton() : const SizedBox.shrink();
    }
    if (ledger.connections.isEmpty) return const SizedBox.shrink();

    var owed = 0, owe = 0;
    for (final c in ledger.connections) {
      final bals = friendBalances(
        myUid: me.uid,
        friendUid: c.otherUid(me.uid),
        expenses: ledger.expenses,
        settlements: ledger.settlements,
      );
      for (final b in bals) {
        if (b.currency != Money.ledgerCurrency) continue;
        if (b.netMinor > 0) owed += b.netMinor;
        if (b.netMinor < 0) owe += -b.netMinor;
      }
    }
    final review = ledger.expenses.where((expense) =>
        expense.isActive &&
        expense.shares.any((share) => share.state == ShareState.disputed)).length;

    return Padding(
      padding: const EdgeInsets.only(top: Insets.section, left: Insets.xl, right: Insets.xl),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        SectionHeader('Friends',
            trailing: 'Open →', onTrailingTap: () => context.push('/friends')),
        // Visible while the ledger refetches, so a balance never swaps silently.
        RefreshBar(active: async.isLoading),
        InkWell(
          onTap: () => context.push('/friends'),
          borderRadius: BorderRadius.circular(Radii.card),
          child: SurfaceCard(
            padding: const EdgeInsets.all(16),
            child: Column(children: [
              Row(children: [
                _col('Owed to you', Money(owed), AppColors.green),
                Container(width: 1, height: 34, color: AppColors.hairline),
                _col('You owe', Money(owe), AppColors.amber),
              ]),
              if (review > 0) ...[
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 12),
                  child: Divider(height: 1, color: AppColors.hairline),
                ),
                Row(children: [
                  const Icon(Icons.error_outline,
                      size: 16, color: AppColors.amberText),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                        '$review shared ${review == 1 ? 'expense needs' : 'expenses need'} review',
                        style: AppType.sans(11.5,
                            weight: FontWeight.w500,
                            color: AppColors.amberText)),
                  ),
                  Text('Open ›',
                      style: AppType.sans(11.5,
                          weight: FontWeight.w600, color: AppColors.green)),
                ]),
              ],
            ]),
          ),
        ),
      ]),
    );
  }

  Widget _col(String label, Money m, Color color) => Expanded(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(label,
                style: AppType.sans(11, color: AppColors.textSecondary, weight: FontWeight.w500)),
            const SizedBox(height: 5),
            Text(MoneyFormatter.magnitude(m),
                style: AppType.sans(16, weight: FontWeight.w600, color: color, numeric: true)),
          ]),
        ),
      );
}

/// Friends card while its first snapshot is in flight — same shape, no numbers.
class _FriendsSkeleton extends StatelessWidget {
  const _FriendsSkeleton();

  @override
  Widget build(BuildContext context) {
    return const Padding(
      padding: EdgeInsets.only(top: Insets.section, left: Insets.xl, right: Insets.xl),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        SectionHeader('Friends'),
        RefreshBar(),
        SurfaceCard(
          padding: EdgeInsets.all(16),
          child: Row(children: [
            Expanded(
                child: Padding(
              padding: EdgeInsets.symmetric(horizontal: 12),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                ShimmerBox(width: 72, height: 11),
                SizedBox(height: 7),
                ShimmerBox(width: 88, height: 17),
              ]),
            )),
            Expanded(
                child: Padding(
              padding: EdgeInsets.symmetric(horizontal: 12),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                ShimmerBox(width: 72, height: 11),
                SizedBox(height: 7),
                ShimmerBox(width: 88, height: 17),
              ]),
            )),
          ]),
        ),
      ]),
    );
  }
}
