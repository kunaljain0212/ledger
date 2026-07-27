import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/money/money.dart';
import '../../core/money/money_formatter.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/app_typography.dart';
import '../../data/firestore/firebase_providers.dart';
import '../../data/ledger_repository.dart';
import '../../data/providers.dart';
import '../../domain/enums.dart';
import '../../domain/models/ledger_transaction.dart';
import '../../widgets/common.dart';
import '../../widgets/transaction_row.dart';

/// Searchable, filterable ledger. The monthly header excludes transfers and
/// adjustments from the in/out totals.
class TransactionsScreen extends ConsumerStatefulWidget {
  const TransactionsScreen({super.key});

  @override
  ConsumerState<TransactionsScreen> createState() => _TransactionsScreenState();
}

class _TransactionsScreenState extends ConsumerState<TransactionsScreen> {
  static const _filters = ['All', 'Expenses', 'Income', 'Transfers', 'Refunds'];
  String _filter = 'All';
  bool _searching = false;
  String _query = '';
  bool _oldestFirst = false;
  final _searchCtrl = TextEditingController();

  /// The loaded-count at which we last asked for an older page, so scrolling
  /// doesn't fire duplicate requests before the widened window arrives.
  int _requestedAtCount = -1;

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  bool _matchesKind(LedgerTransaction t) => switch (_filter) {
        'Expenses' => t.kind == TransactionKind.expense,
        'Income' => t.kind == TransactionKind.income,
        'Transfers' => t.kind == TransactionKind.transfer,
        'Refunds' => t.kind == TransactionKind.refund,
        _ => true,
      };

  bool _matchesQuery(LedgerTransaction t, String? tagName) {
    final q = _query.trim().toLowerCase();
    if (q.isEmpty) return true;
    return t.title.toLowerCase().contains(q) ||
        (tagName?.toLowerCase().contains(q) ?? false) ||
        (t.source?.label?.toLowerCase().contains(q) ?? false) ||
        (t.destination?.label?.toLowerCase().contains(q) ?? false) ||
        (t.amountMinor ~/ 100).toString().contains(q);
  }

  String _dayLabel(DateTime d) {
    const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    final n = DateTime.now();
    final now = DateTime(n.year, n.month, n.day);
    final diff = now.difference(DateTime(d.year, d.month, d.day)).inDays;
    if (diff == 0) return 'Today · ${d.day} ${months[d.month - 1]}';
    if (diff == 1) return 'Yesterday · ${d.day} ${months[d.month - 1]}';
    return '${d.day} ${months[d.month - 1]}';
  }

  /// Loads the next page of older transactions when the list nears its end.
  bool _onScroll(ScrollNotification n, LedgerRepository repo) {
    if (!repo.hasMoreTransactions) return false;
    if (n.metrics.pixels < n.metrics.maxScrollExtent - 400) return false;
    final count = repo.transactions.length;
    if (count == _requestedAtCount) return false; // already asked at this size
    _requestedAtCount = count;
    ref.read(ledgerSourceProvider)?.loadMoreTransactions();
    return false;
  }

  Future<void> _pickSort() async {
    final oldest = await showModalBottomSheet<bool>(
      context: context,
      backgroundColor: AppColors.canvas,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(Radii.sheet))),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(Insets.xl, 16, Insets.xl, 24),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Sort by', style: AppType.sans(16, weight: FontWeight.w600)),
            const SizedBox(height: 12),
            _SortOption(label: 'Newest first', selected: !_oldestFirst, onTap: () => Navigator.pop(ctx, false)),
            _SortOption(label: 'Oldest first', selected: _oldestFirst, onTap: () => Navigator.pop(ctx, true)),
          ]),
        ),
      ),
    );
    if (oldest != null) setState(() => _oldestFirst = oldest);
  }

  @override
  Widget build(BuildContext context) {
    final repo = ref.watch(ledgerRepositoryProvider);
    final hidden = ref.watch(hiddenBalanceProvider);
    final all = [
      for (final t in repo.transactions)
        if (_matchesKind(t) && _matchesQuery(t, repo.tagById(t.tagId)?.name)) t,
    ];
    final txns = _oldestFirst ? all.reversed.toList() : all;

    // Group by day, preserving date order.
    final groups = <String, List<LedgerTransaction>>{};
    for (final t in txns) {
      groups.putIfAbsent(_dayLabel(t.date), () => []).add(t);
    }

    // Header in/out totals (analytics: exclude transfers & adjustments;
    // refunds net against spending).
    var income = 0, spending = 0;
    for (final t in txns) {
      if (t.kind == TransactionKind.income) income += t.amountMinor;
      if (t.kind == TransactionKind.expense) spending += t.amountMinor;
      if (t.kind == TransactionKind.refund) spending -= t.amountMinor;
    }

    return SafeArea(
      bottom: false,
      child: NotificationListener<ScrollNotification>(
        onNotification: (n) => _onScroll(n, repo),
        child: ListView(
          padding: const EdgeInsets.only(bottom: 116),
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: Insets.xl),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  Expanded(child: Text('Transactions', style: AppType.screenTitle)),
                  _SquareIcon(
                      icon: _searching ? Icons.close : Icons.search,
                      onTap: () => setState(() {
                            _searching = !_searching;
                            if (!_searching) {
                              _query = '';
                              _searchCtrl.clear();
                            }
                          })),
                  const SizedBox(width: 8),
                  _SquareIcon(icon: Icons.tune, dark: true, onTap: _pickSort),
                ]),
                if (_searching) ...[
                  const SizedBox(height: 11),
                  _SearchBar(
                    controller: _searchCtrl,
                    onChanged: (v) => setState(() => _query = v),
                  ),
                ],
                const SizedBox(height: 13),
                SizedBox(
                  height: 32,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    itemCount: _filters.length,
                    separatorBuilder: (_, _) => const SizedBox(width: 7),
                    itemBuilder: (_, i) => LedgerChip(_filters[i],
                        selected: _filter == _filters[i],
                        onTap: () => setState(() => _filter = _filters[i])),
                  ),
                ),
                const SizedBox(height: 14),
                _SummaryBar(
                    count: txns.length,
                    income: Money(income),
                    spending: Money(spending),
                    hasMore: repo.hasMoreTransactions,
                    hidden: hidden),
              ]),
            ),
            const SizedBox(height: 18),
            if (groups.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: Insets.xl),
                child: SurfaceCard(
                  padding: const EdgeInsets.all(20),
                  child: Center(
                      child: Text(
                          _query.isNotEmpty ? 'No transactions match your search.' : 'No transactions yet.',
                          style: AppType.sans(12.5, color: AppColors.textTertiary))),
                ),
              ),
            for (final entry in groups.entries) ...[
              Padding(
                padding: const EdgeInsets.fromLTRB(Insets.xl, 0, Insets.xl, 8),
                child: _DayHeader(label: entry.key, txns: entry.value, hidden: hidden),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: Insets.xl),
                child: SurfaceCard(
                  clip: true,
                  padding: EdgeInsets.zero,
                  child: Column(children: [
                    for (var i = 0; i < entry.value.length; i++)
                      TransactionRow(
                        entry.value[i],
                        hidden: hidden,
                        flag: _flagFor(entry.value[i]),
                        onTap: () => context.push('/txn/${entry.value[i].id}'),
                        meta:
                            '${repo.tagById(entry.value[i].tagId)?.name ?? entry.value[i].kind.label} · ${entry.value[i].source?.label ?? entry.value[i].destination?.label ?? ''}',
                        divider: i < entry.value.length - 1,
                      ),
                  ]),
                ),
              ),
              const SizedBox(height: 16),
            ],
            if (repo.hasMoreTransactions) const _PaginationSpinner(),
          ],
        ),
      ),
    );
  }

  String? _flagFor(LedgerTransaction t) {
    if (t.kind == TransactionKind.refund) return 'Refund';
    if (t.kind == TransactionKind.adjustment) return 'Not income';
    return null;
  }
}

class _SummaryBar extends StatelessWidget {
  const _SummaryBar(
      {required this.count,
      required this.income,
      required this.spending,
      required this.hasMore,
      required this.hidden});
  final int count;
  final Money income;
  final Money spending;
  final bool hasMore;
  final bool hidden;

  static const _months = [
    'JANUARY', 'FEBRUARY', 'MARCH', 'APRIL', 'MAY', 'JUNE',
    'JULY', 'AUGUST', 'SEPTEMBER', 'OCTOBER', 'NOVEMBER', 'DECEMBER'
  ];

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 14),
      decoration: BoxDecoration(
          color: AppColors.inkCard, borderRadius: BorderRadius.circular(15)),
      child: Row(children: [
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('${_months[now.month - 1]} ${now.year} · SHOWN',
                style: AppType.sans(10.5,
                    weight: FontWeight.w500,
                    color: AppColors.textOnInk.withValues(alpha: .55),
                    letterSpacing: .7)),
            const SizedBox(height: 4),
            Text(hasMore ? '$count loaded · scroll for older' : '$count shown',
                style: AppType.sans(15, weight: FontWeight.w600, color: AppColors.textOnInk, numeric: true)),
          ]),
        ),
        Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
          Text('${MoneyFormatter.withFlowSign(income, hidden: hidden)} in',
              style: AppType.sans(12, weight: FontWeight.w500, color: AppColors.greenOnInk, numeric: true)),
          const SizedBox(height: 2),
          Text('−${MoneyFormatter.magnitude(spending)} out',
              style: AppType.sans(12, weight: FontWeight.w500, color: AppColors.terracottaOnInk, numeric: true)),
        ]),
      ]),
    );
  }
}

class _DayHeader extends StatelessWidget {
  const _DayHeader({required this.label, required this.txns, required this.hidden});
  final String label;
  final List<LedgerTransaction> txns;
  final bool hidden;

  @override
  Widget build(BuildContext context) {
    var out = 0;
    for (final t in txns) {
      if (t.kind == TransactionKind.expense) out += t.amountMinor;
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.baseline,
      textBaseline: TextBaseline.alphabetic,
      children: [
        Expanded(
          child: Text(label.toUpperCase(),
              style: AppType.sans(11,
                  weight: FontWeight.w600, color: AppColors.textTertiary, letterSpacing: .4)),
        ),
        Text(out > 0 ? '−${MoneyFormatter.magnitude(Money(out))}' : '—',
            style: AppType.sans(11, weight: FontWeight.w500, color: AppColors.textTertiary, numeric: true)),
      ],
    );
  }
}

class _PaginationSpinner extends StatelessWidget {
  const _PaginationSpinner();

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
        const SizedBox(
            width: 14,
            height: 14,
            child: CircularProgressIndicator(strokeWidth: 2, color: AppColors.green)),
        const SizedBox(width: 8),
        Text('Loading older transactions…',
            style: AppType.sans(11.5, color: AppColors.textTertiary)),
      ]),
    );
  }
}

class _SquareIcon extends StatelessWidget {
  const _SquareIcon({required this.icon, this.dark = false, this.onTap});
  final IconData icon;
  final bool dark;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 36,
        height: 36,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: dark ? AppColors.inkCard : AppColors.surface,
          borderRadius: BorderRadius.circular(Radii.badge),
          border: dark ? null : Border.all(color: AppColors.hairline),
        ),
        child: Icon(icon, size: 16, color: dark ? AppColors.textOnInk : AppColors.neutralFg),
      ),
    );
  }
}

/// Inline search field shown when the search icon is toggled on.
class _SearchBar extends StatelessWidget {
  const _SearchBar({required this.controller, required this.onChanged});
  final TextEditingController controller;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 40,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
          color: AppColors.surface,
          borderRadius: BorderRadius.circular(Radii.button),
          border: Border.all(color: AppColors.hairline)),
      child: Row(children: [
        const Icon(Icons.search, size: 16, color: AppColors.textQuaternary),
        const SizedBox(width: 9),
        Expanded(
          child: TextField(
            controller: controller,
            autofocus: true,
            onChanged: onChanged,
            style: AppType.sans(13.5, weight: FontWeight.w500),
            cursorColor: AppColors.green,
            decoration: InputDecoration(
              isDense: true,
              border: InputBorder.none,
              hintText: 'Search title, tag, account or amount',
              hintStyle: AppType.sans(13, color: AppColors.textQuaternary),
            ),
          ),
        ),
      ]),
    );
  }
}

class _SortOption extends StatelessWidget {
  const _SortOption({required this.label, required this.selected, required this.onTap});
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 11),
        child: Row(children: [
          Expanded(child: Text(label, style: AppType.sans(14, weight: FontWeight.w500))),
          if (selected) const Icon(Icons.check, size: 18, color: AppColors.green),
        ]),
      ),
    );
  }
}
