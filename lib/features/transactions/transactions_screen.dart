import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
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
import '../../widgets/sheets.dart';
import '../../widgets/transaction_row.dart';

/// A filter handoff used when another dashboard opens the Activity tab.
/// A null tag id represents uncategorized transactions.
class ActivityViewRequest {
  const ActivityViewRequest({
    this.kindFilter = 'All',
    this.tagIds,
    this.tagLabel,
  });

  final String kindFilter;
  final Set<String?>? tagIds;
  final String? tagLabel;
}

/// Advanced filters chosen in the filter sheet. Null fields are inactive.
class _TxnFilters {
  const _TxnFilters({
    this.range,
    this.accountId,
    this.tagId,
    this.minMinor,
    this.maxMinor,
  });

  final DateTimeRange? range;
  final String? accountId;
  final String? tagId;
  final int? minMinor;
  final int? maxMinor;

  bool get isEmpty =>
      range == null && accountId == null && tagId == null && minMinor == null && maxMinor == null;

  _TxnFilters copyWith({
    DateTimeRange? Function()? range,
    String? Function()? accountId,
    String? Function()? tagId,
    int? Function()? minMinor,
    int? Function()? maxMinor,
  }) =>
      _TxnFilters(
        range: range == null ? this.range : range(),
        accountId: accountId == null ? this.accountId : accountId(),
        tagId: tagId == null ? this.tagId : tagId(),
        minMinor: minMinor == null ? this.minMinor : minMinor(),
        maxMinor: maxMinor == null ? this.maxMinor : maxMinor(),
      );
}

/// Searchable, filterable ledger. The monthly header excludes transfers and
/// adjustments from the in/out totals.
class TransactionsScreen extends ConsumerStatefulWidget {
  const TransactionsScreen({super.key, this.request = const ActivityViewRequest()});

  final ActivityViewRequest request;

  @override
  ConsumerState<TransactionsScreen> createState() => _TransactionsScreenState();
}

class _TransactionsScreenState extends ConsumerState<TransactionsScreen> {
  static const _filters = ['All', 'Expenses', 'Income', 'Transfers', 'Refunds', 'Settlements'];
  late String _filter = widget.request.kindFilter;
  late Set<String?>? _linkedTagIds = widget.request.tagIds;
  late String? _linkedTagLabel = widget.request.tagLabel;
  bool _searching = false;
  String _query = '';
  bool _oldestFirst = false;
  _TxnFilters _adv = const _TxnFilters();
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
        'Settlements' => t.kind == TransactionKind.settlement,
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

  /// Applies the advanced filter-sheet criteria.
  bool _matchesAdvanced(LedgerTransaction t) {
    final f = _adv;
    if (_linkedTagIds != null && !_linkedTagIds!.contains(t.tagId)) return false;
    if (f.range != null) {
      final day = DateTime(t.date.year, t.date.month, t.date.day);
      final start = DateTime(f.range!.start.year, f.range!.start.month, f.range!.start.day);
      final end = DateTime(f.range!.end.year, f.range!.end.month, f.range!.end.day);
      if (day.isBefore(start) || day.isAfter(end)) return false;
    }
    if (f.accountId != null &&
        t.source?.accountId != f.accountId &&
        t.destination?.accountId != f.accountId) {
      return false;
    }
    if (f.tagId != null && t.tagId != f.tagId) return false;
    if (f.minMinor != null && t.amountMinor < f.minMinor!) return false;
    if (f.maxMinor != null && t.amountMinor > f.maxMinor!) return false;
    return true;
  }

  /// Label for a day group; the year is appended when it isn't the current one
  /// so "5 Mar 2025" and "5 Mar 2026" stay distinguishable.
  String _dayLabel(DateTime d) {
    const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    final n = DateTime.now();
    final now = DateTime(n.year, n.month, n.day);
    final diff = now.difference(DateTime(d.year, d.month, d.day)).inDays;
    final year = d.year == n.year ? '' : ' ${d.year}';
    if (diff == 0) return 'Today · ${d.day} ${months[d.month - 1]}';
    if (diff == 1) return 'Yesterday · ${d.day} ${months[d.month - 1]}';
    return '${d.day} ${months[d.month - 1]}$year';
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

  Future<void> _openFilterSheet(LedgerRepository repo) async {
    final result = await showModalBottomSheet<(_TxnFilters, bool)>(
      context: context,
      backgroundColor: AppColors.canvas,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(Radii.sheet))),
      builder: (ctx) => _FilterSheet(
        initial: _adv,
        oldestFirst: _oldestFirst,
        repo: repo,
      ),
    );
    if (result != null) {
      setState(() {
        _adv = result.$1;
        _oldestFirst = result.$2;
      });
    }
  }

  /// Removable chips describing the active advanced filters.
  List<Widget> _activeFilterChips(LedgerRepository repo) {
    if (_adv.isEmpty && _linkedTagIds == null) return const [];
    final chips = <Widget>[];
    void chip(String label, VoidCallback onRemove) {
      chips.add(_RemovableChip(label: label, onRemove: onRemove));
    }

    if (_adv.range != null) {
      chip(
          '${_dayLabel(_adv.range!.start)} – ${_dayLabel(_adv.range!.end)}',
          () => setState(() => _adv = _adv.copyWith(range: () => null)));
    }
    if (_adv.accountId != null) {
      chip(repo.accountById(_adv.accountId!)?.name ?? 'Account',
          () => setState(() => _adv = _adv.copyWith(accountId: () => null)));
    }
    if (_adv.tagId != null) {
      chip(repo.tagById(_adv.tagId!)?.name ?? 'Tag',
          () => setState(() => _adv = _adv.copyWith(tagId: () => null)));
    }
    if (_linkedTagIds != null) {
      chip(_linkedTagLabel ?? 'Tags', () => setState(() {
            _linkedTagIds = null;
            _linkedTagLabel = null;
          }));
    }
    if (_adv.minMinor != null) {
      chip('≥ ${MoneyFormatter.magnitude(Money(_adv.minMinor!))}',
          () => setState(() => _adv = _adv.copyWith(minMinor: () => null)));
    }
    if (_adv.maxMinor != null) {
      chip('≤ ${MoneyFormatter.magnitude(Money(_adv.maxMinor!))}',
          () => setState(() => _adv = _adv.copyWith(maxMinor: () => null)));
    }
    chips.add(GestureDetector(
      onTap: () => setState(() {
        _adv = const _TxnFilters();
        _linkedTagIds = null;
        _linkedTagLabel = null;
      }),
      child: Container(
        height: 28,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        alignment: Alignment.center,
        child: Text('Reset',
            style: AppType.sans(11.5, weight: FontWeight.w600, color: AppColors.terracotta)),
      ),
    ));
    return chips;
  }

  @override
  Widget build(BuildContext context) {
    final repo = ref.watch(ledgerRepositoryProvider);
    final hidden = ref.watch(hiddenBalanceProvider);
    final all = [
      for (final t in repo.transactions)
        if (_matchesKind(t) &&
            _matchesQuery(t, repo.tagById(t.tagId)?.name) &&
            _matchesAdvanced(t))
          t,
    ];
    final txns = _oldestFirst ? all.reversed.toList() : all;

    // Group by actual calendar date, preserving date order.
    final groups = <DateTime, List<LedgerTransaction>>{};
    for (final t in txns) {
      groups
          .putIfAbsent(DateTime(t.date.year, t.date.month, t.date.day), () => [])
          .add(t);
    }

    // Header in/out totals (analytics: exclude transfers, adjustments &
    // settlements; shared expenses count only my share; refunds net against
    // spending).
    var income = 0, spending = 0;
    for (final t in txns) {
      if (!t.countsInAnalytics) continue;
      if (t.kind == TransactionKind.income) income += t.amountMinor;
      if (t.kind == TransactionKind.expense) spending += t.analyticsMinor;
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
                  _SquareIcon(icon: Icons.tune, dark: true, onTap: () => _openFilterSheet(repo)),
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
                if (!_adv.isEmpty || _linkedTagIds != null) ...[
                  const SizedBox(height: 8),
                  Wrap(spacing: 6, runSpacing: 6, children: _activeFilterChips(repo)),
                ],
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
                      child: !repo.loaded
                          ? const Padding(
                              padding: EdgeInsets.symmetric(vertical: 6),
                              child: SizedBox(
                                  width: 18,
                                  height: 18,
                                  child: CircularProgressIndicator(
                                      strokeWidth: 2, color: AppColors.green)),
                            )
                          : Text(
                              _query.isNotEmpty || !_adv.isEmpty || _linkedTagIds != null
                                  ? 'No transactions match your filters.'
                                  : 'No transactions yet.',
                              style: AppType.sans(12.5, color: AppColors.textTertiary))),
                ),
              ),
            for (final entry in groups.entries) ...[
              Padding(
                padding: const EdgeInsets.fromLTRB(Insets.xl, 0, Insets.xl, 8),
                child: _DayHeader(label: _dayLabel(entry.key), txns: entry.value, hidden: hidden),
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
                        meta: transactionMeta(
                            entry.value[i], repo.tagById(entry.value[i].tagId)?.name),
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
    if (t.sharedExpenseId != null && t.kind == TransactionKind.expense) {
      return 'Shared';
    }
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

  @override
  Widget build(BuildContext context) {
    // A net refund month means "out" is actually an inflow — show it signed
    // instead of forcing a minus in front of the magnitude.
    final out = Money(-spending.minorUnits, currency: spending.currency);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 14),
      decoration: BoxDecoration(
          color: AppColors.inkCard, borderRadius: BorderRadius.circular(15)),
      child: Row(children: [
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('SHOWN TRANSACTIONS',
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
          Text('${MoneyFormatter.withFlowSign(out, hidden: hidden)} out',
              style: AppType.sans(12,
                  weight: FontWeight.w500,
                  color: out.isPositive ? AppColors.greenOnInk : AppColors.terracottaOnInk,
                  numeric: true)),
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
      if (t.kind == TransactionKind.expense) out += t.analyticsMinor;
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
        Text(
            out > 0
                ? (hidden ? MoneyFormatter.hiddenMask : '−${MoneyFormatter.magnitude(Money(out))}')
                : '—',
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

/// Small removable chip describing one active advanced filter.
class _RemovableChip extends StatelessWidget {
  const _RemovableChip({required this.label, required this.onRemove});
  final String label;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onRemove,
      child: Container(
        height: 28,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: BoxDecoration(
          color: AppColors.inkCard,
          borderRadius: BorderRadius.circular(9),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Text(label,
              style: AppType.sans(11.5, weight: FontWeight.w500, color: AppColors.textOnInk)),
          const SizedBox(width: 5),
          Icon(Icons.close, size: 12, color: AppColors.textOnInk.withValues(alpha: .7)),
        ]),
      ),
    );
  }
}

/// Bottom sheet with sort order + advanced filters. Pops
/// `(_TxnFilters, oldestFirst)` on Apply, or null when dismissed.
class _FilterSheet extends StatefulWidget {
  const _FilterSheet({required this.initial, required this.oldestFirst, required this.repo});
  final _TxnFilters initial;
  final bool oldestFirst;
  final LedgerRepository repo;

  @override
  State<_FilterSheet> createState() => _FilterSheetState();
}

class _FilterSheetState extends State<_FilterSheet> {
  late DateTimeRange? _range = widget.initial.range;
  late String? _accountId = widget.initial.accountId;
  late String? _tagId = widget.initial.tagId;
  late bool _oldestFirst = widget.oldestFirst;
  late final TextEditingController _minCtrl = TextEditingController(
      text: widget.initial.minMinor == null ? '' : '${widget.initial.minMinor! ~/ 100}');
  late final TextEditingController _maxCtrl = TextEditingController(
      text: widget.initial.maxMinor == null ? '' : '${widget.initial.maxMinor! ~/ 100}');

  @override
  void dispose() {
    _minCtrl.dispose();
    _maxCtrl.dispose();
    super.dispose();
  }

  static String _d(DateTime d) {
    const m = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    return '${d.day} ${m[d.month - 1]} ${d.year}';
  }

  Future<void> _pickRange() async {
    final now = DateTime.now();
    final picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2000),
      lastDate: DateTime(now.year + 1, 12, 31),
      initialDateRange: _range,
    );
    if (picked != null) setState(() => _range = picked);
  }

  Future<void> _pickAccount() async {
    final picked = await showPickerSheet(
      context,
      title: 'Filter by account',
      searchHint: 'Search accounts',
      items: [
        for (final a in widget.repo.accounts)
          PickerItem(
              id: a.id,
              label: a.name,
              meta: a.type.label,
              glyph: a.initial,
              tone: a.colorTone),
      ],
      selectedId: _accountId,
    );
    if (picked != null) setState(() => _accountId = picked);
  }

  Future<void> _pickTag() async {
    final picked = await showPickerSheet(
      context,
      title: 'Filter by tag',
      searchHint: 'Search tags',
      items: [
        for (final t in widget.repo.tags)
          PickerItem(id: t.id, label: t.name, glyph: t.glyph, tone: t.colorTone),
      ],
      selectedId: _tagId,
    );
    if (picked != null) setState(() => _tagId = picked);
  }

  void _apply() {
    final min = int.tryParse(_minCtrl.text.trim());
    final max = int.tryParse(_maxCtrl.text.trim());
    Navigator.pop(context, (
      _TxnFilters(
        range: _range,
        accountId: _accountId,
        tagId: _tagId,
        minMinor: min == null ? null : min * 100,
        maxMinor: max == null ? null : max * 100,
      ),
      _oldestFirst,
    ));
  }

  void _reset() {
    setState(() {
      _range = null;
      _accountId = null;
      _tagId = null;
      _minCtrl.clear();
      _maxCtrl.clear();
    });
  }

  @override
  Widget build(BuildContext context) {
    final repo = widget.repo;
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
        child: SingleChildScrollView(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(Insets.xl, 16, Insets.xl, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(children: [
                  Expanded(
                      child: Text('Filter & sort', style: AppType.sans(16, weight: FontWeight.w600))),
                  GestureDetector(
                    onTap: _reset,
                    child: Text('Reset',
                        style: AppType.sans(13, weight: FontWeight.w600, color: AppColors.terracotta)),
                  ),
                ]),
                const SizedBox(height: 10),
                Text('SORT', style: AppType.overline),
                _SortOption(
                    label: 'Newest first',
                    selected: !_oldestFirst,
                    onTap: () => setState(() => _oldestFirst = false)),
                _SortOption(
                    label: 'Oldest first',
                    selected: _oldestFirst,
                    onTap: () => setState(() => _oldestFirst = true)),
                const SizedBox(height: 8),
                Text('FILTERS', style: AppType.overline),
                const SizedBox(height: 8),
                _PickRow(
                  label: 'Date range',
                  value: _range == null ? null : '${_d(_range!.start)} – ${_d(_range!.end)}',
                  placeholder: 'Any dates',
                  onTap: _pickRange,
                  onClear: _range == null ? null : () => setState(() => _range = null),
                ),
                const SizedBox(height: 8),
                _PickRow(
                  label: 'Account',
                  value: _accountId == null ? null : repo.accountById(_accountId!)?.name,
                  placeholder: 'Any account',
                  onTap: _pickAccount,
                  onClear: _accountId == null ? null : () => setState(() => _accountId = null),
                ),
                const SizedBox(height: 8),
                _PickRow(
                  label: 'Tag',
                  value: _tagId == null ? null : repo.tagById(_tagId!)?.name,
                  placeholder: 'Any tag',
                  onTap: _pickTag,
                  onClear: _tagId == null ? null : () => setState(() => _tagId = null),
                ),
                const SizedBox(height: 8),
                Row(children: [
                  Expanded(child: _AmountField(label: 'Min amount (₹)', controller: _minCtrl)),
                  const SizedBox(width: 8),
                  Expanded(child: _AmountField(label: 'Max amount (₹)', controller: _maxCtrl)),
                ]),
                const SizedBox(height: 16),
                GestureDetector(
                  onTap: _apply,
                  child: Container(
                    height: 46,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                        color: AppColors.inkCard,
                        borderRadius: BorderRadius.circular(Radii.button)),
                    child: Text('Apply',
                        style: AppType.sans(13.5,
                            weight: FontWeight.w600, color: AppColors.textOnInk)),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// One tappable filter row with an optional clear affordance.
class _PickRow extends StatelessWidget {
  const _PickRow(
      {required this.label,
      required this.value,
      required this.placeholder,
      required this.onTap,
      this.onClear});
  final String label;
  final String? value;
  final String placeholder;
  final VoidCallback onTap;
  final VoidCallback? onClear;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: AppColors.surface,
          borderRadius: BorderRadius.circular(Radii.field),
          border: Border.all(color: AppColors.hairline),
        ),
        child: Row(children: [
          SizedBox(
              width: 88,
              child: Text(label, style: AppType.sans(11, color: AppColors.textTertiary))),
          Expanded(
            child: Text(value ?? placeholder,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppType.sans(13,
                    weight: FontWeight.w500,
                    color: value == null ? AppColors.textQuaternary : AppColors.textPrimary)),
          ),
          if (onClear != null)
            GestureDetector(
              onTap: onClear,
              child: const Padding(
                padding: EdgeInsets.only(left: 8),
                child: Icon(Icons.close, size: 15, color: AppColors.textQuaternary),
              ),
            ),
        ]),
      ),
    );
  }
}

class _AmountField extends StatelessWidget {
  const _AmountField({required this.label, required this.controller});
  final String label;
  final TextEditingController controller;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(Radii.field),
        border: Border.all(color: AppColors.hairline),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(label, style: AppType.sans(10.5, color: AppColors.textTertiary)),
        TextField(
          controller: controller,
          keyboardType: TextInputType.number,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
          style: AppType.sans(13.5, weight: FontWeight.w600, numeric: true),
          cursorColor: AppColors.green,
          decoration: InputDecoration(
            isDense: true,
            contentPadding: const EdgeInsets.only(top: 3, bottom: 3),
            border: InputBorder.none,
            hintText: 'Any',
            hintStyle: AppType.sans(13.5, color: AppColors.textQuaternary),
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
