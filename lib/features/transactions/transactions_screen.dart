import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/money/money.dart';
import '../../core/money/money_formatter.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/app_typography.dart';
import '../../data/firestore/firebase_providers.dart';
import '../../data/activity_results.dart';
import '../../data/insights.dart';
import '../../data/firestore/shared_providers.dart';
import '../../data/firestore/transaction_search.dart';
import '../../data/ledger_repository.dart';
import '../../data/providers.dart';
import '../../domain/enums.dart';
import '../../domain/models/ledger_transaction.dart';
import '../../domain/shared/shared_models.dart';
import '../../domain/txn_filters.dart';
import '../../widgets/async.dart';
import '../../widgets/common.dart';
import '../../widgets/sheets.dart';
import '../../widgets/transaction_row.dart';
import '../../widgets/txn_filter_sheet.dart';
import 'add_transaction_screen.dart';

/// A filter handoff used when another dashboard opens the Activity tab.
/// A null tag id represents uncategorized transactions.
class ActivityViewRequest {
  const ActivityViewRequest({
    this.kindFilter = 'All',
    this.tagIds,
    this.tagLabel,
    this.range,
    this.accountId,
  });

  final String kindFilter;
  final Set<String?>? tagIds;
  final String? tagLabel;

  /// The window the sending screen was showing. Insights hands its own over, so
  /// tapping a bar there lands on the rows that bar was drawn from rather than
  /// on the whole ledger.
  final DateTimeRange? range;

  /// The account the sending screen was narrowed to, for the same reason: a bar
  /// drawn from one card's spend must not open on every account's.
  final String? accountId;
}

/// Group key for the single flat run used by the amount sorts — never a real
/// calendar day, so it can't collide with one.
final _flatGroupKey = DateTime.fromMillisecondsSinceEpoch(0);

/// Searchable, filterable ledger. The monthly header excludes transfers and
/// adjustments from the in/out totals.
class TransactionsScreen extends ConsumerStatefulWidget {
  const TransactionsScreen({super.key, this.request = const ActivityViewRequest()});

  final ActivityViewRequest request;

  @override
  ConsumerState<TransactionsScreen> createState() => _TransactionsScreenState();
}

class _TransactionsScreenState extends ConsumerState<TransactionsScreen> {
  /// "Split" isn't a [TransactionKind] — it selects the expense entries that
  /// belong to a shared expense (both the payer's full charge and a
  /// participant's own share), which is how people think of them.
  static const _filters = [
    'All',
    'Expenses',
    'Income',
    'Split',
    'Transfers',
    'Refunds',
    'Settlements',
    'Adjustments',
  ];
  late String _filter = widget.request.kindFilter;
  late Set<String?>? _linkedTagIds = widget.request.tagIds;
  late String? _linkedTagLabel = widget.request.tagLabel;
  bool _searching = false;
  String _query = '';
  TxnSort _sort = TxnSort.newest;

  /// No filter until the user asks for one. Activity used to open on the current
  /// month so its header figures meant something; the month summary card owns
  /// those now and fetches them itself, which frees the list to be the whole
  /// ledger.
  late TxnFilters _adv = TxnFilters(
      range: widget.request.range, accountId: widget.request.accountId);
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
        'Split' => t.sharedExpenseId != null &&
            t.kind == TransactionKind.expense,
        'Transfers' => t.kind == TransactionKind.transfer,
        'Refunds' => t.kind == TransactionKind.refund,
        'Settlements' => t.kind == TransactionKind.settlement,
        'Adjustments' => t.kind == TransactionKind.adjustment,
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

  /// Applies the filter-sheet criteria plus the Insights tag hand-off.
  bool _matchesAdvanced(LedgerTransaction t) {
    if (_linkedTagIds != null && !_linkedTagIds!.contains(t.tagId)) return false;
    return _adv.matches(t);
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

  /// The filters, sort and search as the server understands them.
  ///
  /// Tag *names* are resolved here, not indexed server-side: the repository holds
  /// every tag synchronously, so a rename can never leave a stale name in the
  /// search index.
  TxnCriteria _criteria(LedgerRepository repo) {
    final q = _query.trim();
    final needle = q.toLowerCase();
    final linked = _linkedTagIds;
    return TxnCriteria(
      q: q,
      kind: switch (_filter) {
        'Expenses' => 'expense',
        'Income' => 'income',
        'Split' => 'split',
        'Transfers' => 'transfer',
        'Refunds' => 'refund',
        'Settlements' => 'settlement',
        'Adjustments' => 'adjustment',
        _ => null,
      },
      tagId: _adv.tagId,
      tagIdsAny: q.isEmpty
          ? const []
          : [
              for (final tag in repo.tags)
                if (tag.name.toLowerCase().contains(needle)) tag.id,
            ],
      // The Insights hand-off can carry several tags at once (its "Other" row),
      // and a null id there means uncategorized.
      tagIdsIn: linked == null
          ? const []
          : [for (final id in linked) ?id],
      untaggedIn: linked != null && linked.contains(null),
      accountId: _adv.accountId,
      from: _adv.range == null ? null : isoDay(_adv.range!.start),
      to: _adv.range == null ? null : isoDay(_adv.range!.end),
      minMinor: _adv.minMinor,
      maxMinor: _adv.maxMinor,
      uncategorized: _adv.uncategorizedOnly,
      recurring: _adv.recurringOnly,
      split: _adv.sharedOnly,
      sort: _sort,
    );
  }

  /// Loads the next page when the list nears its end — from the server when the
  /// results are server-ranked, otherwise by widening the streamed window.
  bool _onScroll(ScrollNotification n, LedgerRepository repo) {
    if (n.metrics.pixels < n.metrics.maxScrollExtent - 400) return false;
    final results = ref.read(activityResultsProvider);
    if (!results.local) {
      if (results.hasMore && !results.loadingMore) {
        ref.read(activityResultsProvider.notifier).loadMore();
      }
      return false;
    }
    if (!repo.hasMoreTransactions) return false;
    final count = repo.transactions.length;
    if (count == _requestedAtCount) return false; // already asked at this size
    _requestedAtCount = count;
    ref.read(ledgerSourceProvider)?.loadMoreTransactions();
    return false;
  }

  Future<void> _openFilterSheet(LedgerRepository repo) async {
    final result =
        await showTxnFilterSheet(context, initial: _adv, repo: repo);
    if (result != null) setState(() => _adv = result);
  }

  Future<void> _openSortSheet() async {
    final result = await showSortSheet(context, _sort);
    if (result != null) setState(() => _sort = result);
  }

  /// How many criteria are active — shown on the Filters chip so a filtered-down
  /// list is never mistaken for an empty ledger.
  int get _activeFilterCount =>
      _adv.activeCount + (_linkedTagIds != null ? 1 : 0);

  bool get _isFiltered =>
      _query.isNotEmpty ||
      !_adv.isEmpty ||
      _linkedTagIds != null ||
      _filter != 'All';

  void _clearFilters() => setState(() {
        _adv = const TxnFilters();
        _linkedTagIds = null;
        _linkedTagLabel = null;
        _filter = 'All';
        _query = '';
        _searchCtrl.clear();
      });

  /// The Filters chip's own clear: criteria only. The kind chips and the search
  /// box are visibly their own controls, so wiping them here would undo
  /// something the user can see they didn't ask about.
  void _clearCriteria() => setState(() {
        _adv = const TxnFilters();
        _linkedTagIds = null;
        _linkedTagLabel = null;
      });

  @override
  Widget build(BuildContext context) {
    final repo = ref.watch(ledgerRepositoryProvider);
    final hidden = ref.watch(hiddenBalanceProvider);
    final splits = ref.watch(splitRowInfoProvider);
    // Filtering, sorting and paging run on the server (`searchTransactions`), so
    // "highest amount first" ranks the whole ledger and not just what has been
    // streamed. `sync` is a no-op when the criteria are unchanged, which is what
    // makes it safe to call from build.
    final criteria = _criteria(repo);
    ref.read(activityResultsProvider.notifier).sync(criteria);
    final results = ref.watch(activityResultsProvider);

    final List<LedgerTransaction> txns;
    if (results.local) {
      // No server to ask (signed out, callable not deployed, offline): filter the
      // streamed window in-app, as this screen always did.
      final all = [
        for (final t in repo.transactions)
          if (_matchesKind(t) &&
              _matchesQuery(t, repo.tagById(t.tagId)?.name) &&
              _matchesAdvanced(t))
            t,
      ];
      // `repo.transactions` arrives newest-first, so date order is a reversal;
      // amount order sorts on the figure the row actually shows.
      txns = switch (_sort) {
        TxnSort.newest => all,
        TxnSort.oldest => all.reversed.toList(),
        TxnSort.highest => [...all]
          ..sort((a, b) => b.amountMinor.compareTo(a.amountMinor)),
        TxnSort.lowest => [...all]
          ..sort((a, b) => a.amountMinor.compareTo(b.amountMinor)),
      };
    } else {
      // Balance corrections are not transaction documents (they live in
      // `balanceAdjustments`, streamed in full rather than windowed), so they are
      // merged in here against the same criteria instead of being queried.
      txns = [
        ...results.rows,
        for (final t in repo.transactions)
          if (t.id.startsWith('adj_') && correctionMatches(t, criteria)) t,
      ];
      sortLikeServer(txns, _sort);
    }

    // Group by actual calendar date, preserving date order. Amount order is one
    // flat group instead: day headers would cut the ranking into fragments.
    final groups = <DateTime, List<LedgerTransaction>>{};
    if (_sort.byAmount) {
      if (txns.isNotEmpty) groups[_flatGroupKey] = txns;
    } else {
      for (final t in txns) {
        groups
            .putIfAbsent(DateTime(t.date.year, t.date.month, t.date.day), () => [])
            .add(t);
      }
    }

    // The server counts the whole result set, so the bar describes every match
    // rather than the page in hand. Balance corrections are added on top: they
    // live outside the transactions collection, so the server never saw them.
    //
    // In/out figures used to sit here too. They now belong to the month card,
    // which asks for its own window — a total over "whatever is filtered" was a
    // number nobody could name.
    // One state for the whole list: while a re-query is in flight every row on
    // screen belongs to the previous filter, so the shimmer replaces the list
    // rather than sitting on top of stale days.
    final loadingRows = results.loading || (groups.isEmpty && !repo.loaded);

    final serverTotals = results.totals;
    var matching = serverTotals?.count;
    if (serverTotals != null) {
      for (final t in repo.transactions) {
        if (!t.id.startsWith('adj_') || !correctionMatches(t, criteria)) continue;
        matching = matching! + 1;
      }
    }

    return SafeArea(
      bottom: false,
      child: NotificationListener<ScrollNotification>(
        onNotification: (n) => _onScroll(n, repo),
        child: RefreshIndicator(
          color: AppColors.green,
          // Live Firestore streams keep the list current, so a pull re-runs the
          // things that are *not* streamed: due recurring/statement generation
          // and the shared-expense pull.
          onRefresh: () async {
            await ref.read(catchupRunnerProvider).run();
            if (ref.read(sharedUserProvider) != null) {
              await refreshSharedLedger(ref);
            }
            await ref.read(activityResultsProvider.notifier).refresh();
          },
          child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.only(bottom: 116),
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: Insets.xl),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  // Shown only when this list was drilled into from Insights —
                  // the Activity tab itself is the navigator's first route and
                  // has nowhere to go back to.
                  if (ModalRoute.of(context)?.isFirst == false) ...[
                    _SquareIcon(
                        icon: Icons.adaptive.arrow_back,
                        onTap: () => Navigator.of(context).maybePop()),
                    const SizedBox(width: 10),
                  ],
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
                ]),
                if (_searching) ...[
                  const SizedBox(height: 11),
                  _SearchBar(
                    controller: _searchCtrl,
                    onChanged: (v) => setState(() => _query = v),
                  ),
                ],
                const SizedBox(height: 13),
                // Filters and sort lead the scrolling chip row: the sheet used
                // to hang off a top-right icon, out of thumb reach, and every
                // applied criterion then piled up as its own removable chip.
                SizedBox(
                  height: 32,
                  child: ListView(
                    scrollDirection: Axis.horizontal,
                    children: [
                      FiltersChip(
                          count: _activeFilterCount,
                          onTap: () => _openFilterSheet(repo),
                          onClear: _clearCriteria),
                      const SizedBox(width: 7),
                      LedgerChip(_sort == TxnSort.newest ? 'Sort' : _sort.label,
                          selected: _sort != TxnSort.newest,
                          onTap: _openSortSheet),
                      const SizedBox(width: 7),
                      Container(
                          width: 1,
                          height: 18,
                          margin: const EdgeInsets.symmetric(
                              horizontal: 4, vertical: 7),
                          color: AppColors.hairlineStrong),
                      const SizedBox(width: 7),
                      for (final f in _filters) ...[
                        LedgerChip(f,
                            selected: _filter == f,
                            onTap: () => setState(() => _filter = f)),
                        const SizedBox(width: 7),
                      ],
                    ],
                  ),
                ),
                if (_activeFilterCount > 0) ...[
                  const SizedBox(height: 9),
                  // What the chip's number stands for, in words — readable
                  // without opening the sheet, and one line however many
                  // criteria are on.
                  Text(
                      [
                        ?_linkedTagLabel,
                        filterSummary(_adv, repo),
                      ].where((p) => p.isNotEmpty).join(' · '),
                      style: AppType.sans(11.5,
                          height: 1.4, color: AppColors.textTertiary)),
                ],
                const SizedBox(height: 14),
                _MonthCard(hidden: hidden),
                const SizedBox(height: 10),
                _ResultBar(
                    count: txns.length,
                    sortLabel: _sort.label,
                    loading: results.loading,
                    // In server mode the cursor is what says more exist; the
                    // streamed window's own flag only speaks for local results.
                    hasMore: results.local
                        ? repo.hasMoreTransactions
                        : results.hasMore,
                    matching: matching,
                    exact: serverTotals?.exact ?? true),
              ]),
            ),
            const SizedBox(height: 18),
            // A filter change re-queries the server, so the rows on screen
            // belong to the previous filter until it answers. Shimmer rather
            // than let stale rows sit under a new filter.
            if (loadingRows)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: Insets.xl),
                child: SurfaceCard(
                  clip: true,
                  padding: EdgeInsets.zero,
                  child: const ShimmerRows(rows: 6),
                ),
              )
            else if (groups.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: Insets.xl),
                child: SurfaceCard(
                  padding: const EdgeInsets.all(20),
                  child: Center(
                    child: Column(children: [
                      Text(
                          _isFiltered
                              ? 'No transactions match your filters.'
                              : 'No transactions yet.',
                          style: AppType.sans(12.5, color: AppColors.textTertiary)),
                      if (_isFiltered) ...[
                        const SizedBox(height: 10),
                        GestureDetector(
                          onTap: _clearFilters,
                          child: Text('Clear filters',
                              style: AppType.sans(12.5,
                                  weight: FontWeight.w600, color: AppColors.green)),
                        ),
                      ],
                    ]),
                  ),
                ),
              ),
            if (!loadingRows)
              for (final entry in groups.entries) ...[
              Padding(
                padding: const EdgeInsets.fromLTRB(Insets.xl, 0, Insets.xl, 8),
                child: _DayHeader(
                    label: _sort.byAmount
                        ? '${_sort.label} · ${entry.value.length}'
                        : _dayLabel(entry.key),
                    txns: entry.value,
                    hidden: hidden),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: Insets.xl),
                child: SurfaceCard(
                  clip: true,
                  padding: EdgeInsets.zero,
                  child: Column(children: [
                    for (var i = 0; i < entry.value.length; i++)
                      _SwipeActions(
                        txn: entry.value[i],
                        // Duplicating a split would detach the copy from its
                        // shared document (and a participant's share row has no
                        // account to copy at all) — same rule the detail screen
                        // applies.
                        onDuplicate: entry.value[i].sharedExpenseId != null
                            ? null
                            : () => _duplicate(entry.value[i]),
                        onDestructive: _destructiveActionFor(entry.value[i]),
                        child: TransactionRow(
                          entry.value[i],
                          hidden: hidden,
                          split: splits[entry.value[i].sharedExpenseId],
                          flag: transactionFlag(entry.value[i],
                              split: splits[entry.value[i].sharedExpenseId]),
                          onTap: () => context.push('/txn/${entry.value[i].id}'),
                          meta: transactionMeta(
                              entry.value[i], repo.tagById(entry.value[i].tagId)?.name,
                              split: splits[entry.value[i].sharedExpenseId]),
                          divider: i < entry.value.length - 1,
                        ),
                      ),
                  ]),
                ),
              ),
              const SizedBox(height: 16),
            ],
            if (!loadingRows &&
                (results.local
                    ? repo.hasMoreTransactions
                    : results.hasMore || results.loadingMore))
              const _PaginationSpinner(),
            if (!results.local && results.degraded)
              Padding(
                padding: const EdgeInsets.fromLTRB(Insets.xl, 4, Insets.xl, 0),
                child: Text(
                    'These filters can\'t be narrowed by the database, so the '
                    'search stopped early. Everything shown matches; there may '
                    'be older matches further back.',
                    style: AppType.sans(11,
                        height: 1.5, color: AppColors.textTertiary)),
              ),
            if (results.local && ref.watch(authUidProvider) != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(Insets.xl, 4, Insets.xl, 0),
                child: Text(
                    'Filtering the transactions loaded on this device — the '
                    'search service is unreachable, so results stop at what has '
                    'been downloaded.',
                    style: AppType.sans(11,
                        height: 1.5, color: AppColors.textTertiary)),
              ),
          ],
          ),
        ),
      ),
    );
  }

  /// Swipe-right: reopen the Add screen prefilled from this row, saved as a new
  /// transaction (the same "Duplicate" the detail screen offers).
  void _duplicate(LedgerTransaction t) =>
      context.push('/add', extra: AddTransactionArgs(template: t));

  /// Swipe-left action for [t], or null when nothing destructive is allowed.
  ///
  /// Statement-linked rows are frozen (deleting one would break the statement's
  /// totals). A split the user paid for is cancelled through the shared
  /// document, never deleted, or its `sharedExpenses` doc is orphaned. A
  /// participant's own share row is not deletable at all: the next shared pull
  /// recreates it (see `SharedWriter.reconcileMyShares`), so a delete here
  /// would silently come back.
  _SwipeAction? _destructiveActionFor(LedgerTransaction t) {
    if (t.statementId != null) return null;
    if (t.sharedExpenseId != null) {
      // Settlement rows carry a settlement id in `sharedExpenseId`, not an
      // expense id. Deleting one tombstones a document `reconcileMyLedger`
      // can never recreate (TransactionWriter.create refuses an existing doc),
      // stranding the account balance — so they are never swipe-deletable.
      if (t.kind != TransactionKind.expense) return null;
      final me = ref.read(sharedUserProvider);
      final ledger = ref.read(sharedLedgerProvider).valueOrNull;
      final expense = ledger?.expenses
          .where((e) => e.id == t.sharedExpenseId)
          .firstOrNull;
      if (expense == null ||
          me == null ||
          expense.creatorId != me.uid ||
          !expense.isActive) {
        return null;
      }
      return _SwipeAction(
        label: 'Cancel split',
        run: () => _cancelSplit(t, expense),
      );
    }
    return _SwipeAction(label: 'Delete', run: () => _delete(t));
  }

  Future<void> _delete(LedgerTransaction t) async {
    final repo = ref.read(ledgerRepositoryProvider);
    final account = t.source?.label ?? t.destination?.label;
    final tagName = repo.tagById(t.tagId)?.name;
    final ok = await showLedgerConfirm(
      context,
      title: 'Delete this transaction?',
      body: '${account == null ? 'This' : 'This reverses its effect on $account exactly once and'} '
          '${tagName == null ? 'updates' : 'changes the $tagName total and updates'} spending analytics.',
      confirmLabel: 'Delete',
    );
    if (!ok || !mounted) return;
    final writer = ref.read(transactionWriterProvider);
    if (writer == null) {
      _snack("Not signed in — can't delete.");
      return;
    }
    try {
      await writer.delete(t);
    } catch (_) {
      _snack("Couldn't delete — nothing changed.");
    }
  }

  Future<void> _cancelSplit(LedgerTransaction t, SharedExpense expense) async {
    final ok = await showLedgerConfirm(
      context,
      title: 'Cancel this split?',
      body: 'This reverses the ${t.source?.label ?? 'account'} payment, removes it '
          'from your spending, and updates your balance. Both of you keep it in '
          'history, struck through.',
      confirmLabel: 'Cancel split',
      keepLabel: 'Keep it',
    );
    if (!ok || !mounted) return;
    final writer = ref.read(sharedWriterProvider);
    if (writer == null) return;
    try {
      await writer.cancelSharedExpense(expense);
      await refreshSharedLedger(ref);
    } catch (_) {
      _snack("Couldn't cancel — nothing changed.");
    }
  }

  void _snack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message, style: AppType.sans(13, color: AppColors.textOnInk)),
        backgroundColor: AppColors.inkCard,
        behavior: SnackBarBehavior.floating,
      ),
    );
  }
}

/// A destructive swipe action: what the background reads, and what running it
/// does (each already confirms for itself).
class _SwipeAction {
  const _SwipeAction({required this.label, required this.run});
  final String label;
  final Future<void> Function() run;
}

/// Swipe shortcuts on a transaction row: right for Duplicate, left for the
/// destructive action ([onDestructive], omitted when the row is locked).
///
/// `confirmDismiss` always returns false — the row is never removed from the
/// tree by the gesture. The Firestore stream is the single source of truth for
/// what the list shows, so a deleted row disappears when the write lands and a
/// cancelled or failed action simply springs back.
class _SwipeActions extends StatelessWidget {
  const _SwipeActions({
    required this.txn,
    required this.child,
    required this.onDuplicate,
    required this.onDestructive,
  });
  final LedgerTransaction txn;
  final Widget child;
  final VoidCallback? onDuplicate;
  final _SwipeAction? onDestructive;

  @override
  Widget build(BuildContext context) {
    final destructive = onDestructive;
    final duplicate = onDuplicate;
    return Dismissible(
      key: ValueKey(txn.id),
      direction: switch ((duplicate != null, destructive != null)) {
        (true, true) => DismissDirection.horizontal,
        (true, false) => DismissDirection.startToEnd,
        (false, true) => DismissDirection.endToStart,
        (false, false) => DismissDirection.none,
      },
      background: duplicate == null
          ? const SizedBox.shrink()
          : _background(
              alignment: Alignment.centerLeft,
              color: AppColors.fillStrong,
              fg: AppColors.neutralFg,
              icon: Icons.copy_all_outlined,
              label: 'Duplicate',
            ),
      secondaryBackground: destructive == null
          ? const SizedBox.shrink()
          : _background(
              alignment: Alignment.centerRight,
              color: AppColors.terracottaTintBg,
              fg: AppColors.terracotta,
              icon: Icons.delete_outline,
              label: destructive.label,
            ),
      confirmDismiss: (direction) async {
        if (direction == DismissDirection.startToEnd) {
          duplicate?.call();
        } else if (destructive != null) {
          await destructive.run();
        }
        return false;
      },
      child: child,
    );
  }

  Widget _background({
    required Alignment alignment,
    required Color color,
    required Color fg,
    required IconData icon,
    required String label,
  }) =>
      Container(
        color: color,
        alignment: alignment,
        padding: const EdgeInsets.symmetric(horizontal: 18),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, size: 16, color: fg),
          const SizedBox(width: 6),
          Text(label,
              style: AppType.sans(12.5, weight: FontWeight.w600, color: fg)),
        ]),
      );
}

/// The month card's own placeholder — same height and ink as the real card, so
/// the list below it doesn't jump when the figures land.
class _MonthCardShimmer extends StatelessWidget {
  const _MonthCardShimmer();

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 14),
      decoration: BoxDecoration(
          color: AppColors.inkCard, borderRadius: BorderRadius.circular(15)),
      child: Row(children: [
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('THIS MONTH SO FAR',
                style: AppType.sans(10.5,
                    weight: FontWeight.w500,
                    color: AppColors.textOnInk.withValues(alpha: .55),
                    letterSpacing: .7)),
            const SizedBox(height: 6),
            const ShimmerBox(width: 104, height: 15, onInk: true),
          ]),
        ),
        const Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
          ShimmerBox(width: 74, height: 12, onInk: true),
          SizedBox(height: 4),
          ShimmerBox(width: 62, height: 12, onInk: true),
        ]),
      ]),
    );
  }
}

/// What the list is showing right now — a count and the ranking, no money. The
/// money lives in [_MonthCard], which owns a window of its own.
class _ResultBar extends StatelessWidget {
  const _ResultBar(
      {required this.count,
      required this.sortLabel,
      required this.hasMore,
      this.matching,
      this.exact = true,
      this.loading = false});

  /// Rows on screen right now.
  final int count;
  final String sortLabel;
  final bool hasMore;

  /// Every row matching the filters, counted by the server. Null in local mode,
  /// in which case the label describes the loaded rows and says so.
  final int? matching;

  /// False when the server stopped counting at its scan ceiling.
  final bool exact;

  /// A new count is on its way; the one in hand is the previous filter's.
  final bool loading;

  String get _label {
    final total = matching;
    if (total == null) {
      return hasMore ? '$count loaded · scroll for older' : '$count shown';
    }
    final n = exact ? '$total' : '$total+';
    if (total > count) return '$count of $n';
    return '$n matching';
  }

  @override
  Widget build(BuildContext context) {
    return Row(children: [
      Expanded(
        child: loading
            ? const ShimmerBox(width: 96, height: 12)
            : Text(_label,
                style: AppType.sans(12,
                    weight: FontWeight.w600,
                    color: AppColors.textSecondary,
                    numeric: true)),
      ),
      Text(sortLabel,
          style: AppType.sans(11.5, color: AppColors.textTertiary)),
    ]);
  }
}

/// In and out for the calendar month so far.
///
/// Its window is its own: the list below can be filtered to one card, one tag or
/// last March without moving these figures. Activity used to force a this-month
/// filter on the list so this card had something to add up, which made two
/// unrelated things one control.
class _MonthCard extends ConsumerWidget {
  const _MonthCard({required this.hidden});
  final bool hidden;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final range = RangePreset.thisMonth.range();
    final async = ref.watch(monthToDateTotalsProvider);
    // Only the first load shimmers. A background re-ask (a row was added) keeps
    // the figures on screen: they are about to change by that one row, and
    // blanking the card every time anything is saved would flash on every write.
    if (async.isLoading && !async.hasValue) return const _MonthCardShimmer();
    final totals = async.valueOrNull;
    var income = totals?.incomeMinor ?? 0;
    var spending = totals?.spendingMinor ?? 0;
    if (totals == null) {
      // No server to ask: add up the streamed window over the same month.
      final repo = ref.watch(ledgerRepositoryProvider);
      income = 0;
      spending = 0;
      for (final t in repo.transactions) {
        if (!containsDay(range, t.date) || !t.countsInAnalytics) continue;
        if (t.kind == TransactionKind.income) income += t.amountMinor;
        if (t.kind == TransactionKind.expense) spending += t.analyticsMinor;
        if (t.kind == TransactionKind.refund) spending -= t.amountMinor;
      }
    }
    // A net refund month means "out" is actually an inflow — show it signed
    // instead of forcing a minus in front of the magnitude.
    final out = Money(-spending);
    final net = Money(income - spending);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 14),
      decoration: BoxDecoration(
          color: AppColors.inkCard, borderRadius: BorderRadius.circular(15)),
      child: Row(children: [
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('THIS MONTH SO FAR',
                style: AppType.sans(10.5,
                    weight: FontWeight.w500,
                    color: AppColors.textOnInk.withValues(alpha: .55),
                    letterSpacing: .7)),
            const SizedBox(height: 4),
            Text('${MoneyFormatter.withFlowSign(net, hidden: hidden)} net',
                style: AppType.sans(15,
                    weight: FontWeight.w600,
                    color: AppColors.textOnInk,
                    numeric: true)),
          ]),
        ),
        Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
          Text('${MoneyFormatter.withFlowSign(Money(income), hidden: hidden)} in',
              style: AppType.sans(12,
                  weight: FontWeight.w500,
                  color: AppColors.greenOnInk,
                  numeric: true)),
          const SizedBox(height: 2),
          Text('${MoneyFormatter.withFlowSign(out, hidden: hidden)} out',
              style: AppType.sans(12,
                  weight: FontWeight.w500,
                  color: out.isPositive
                      ? AppColors.greenOnInk
                      : AppColors.terracottaOnInk,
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
  const _SquareIcon({required this.icon, this.onTap});
  final IconData icon;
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
          color: AppColors.surface,
          borderRadius: BorderRadius.circular(Radii.badge),
          border: Border.all(color: AppColors.hairline),
        ),
        child: Icon(icon, size: 16, color: AppColors.neutralFg),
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
