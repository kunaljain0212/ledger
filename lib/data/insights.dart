import 'package:flutter/material.dart' show DateTimeRange;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../domain/enums.dart';
import '../domain/models/ledger_transaction.dart';
import '../domain/recurrence.dart';
import '../domain/txn_filters.dart';
import 'firestore/firebase_providers.dart';
import 'firestore/transaction_search.dart';
import 'ledger_repository.dart';
import 'net_worth_projection.dart';
import 'providers.dart';

/// The window and criteria the Insights screen summarises. Defaults to the
/// month so far — the same filter model Activity uses, so "the Axis card since
/// the 15th" is expressible on both screens instead of neither.
final insightsFilterProvider =
    NotifierProvider<InsightsFilterNotifier, TxnFilters>(
        InsightsFilterNotifier.new);

class InsightsFilterNotifier extends Notifier<TxnFilters> {
  @override
  TxnFilters build() => TxnFilters(range: RangePreset.thisMonth.range());

  void set(TxnFilters f) => state = f;

  /// Clearing drops back to the month so far rather than to all-time: every
  /// figure on the screen is a rate or a period total, and "all time" makes
  /// most of them meaningless.
  void reset() => state = TxnFilters(range: RangePreset.thisMonth.range());
}

/// The server's answer for one filter: flow figures over *every* matching row,
/// plus the same window shifted back for the period-over-period change.
class InsightsPayload {
  const InsightsPayload({
    required this.aggregates,
    required this.prevByTag,
    required this.incomeMinor,
    required this.spendingMinor,
    required this.exact,
  });

  final TxnAggregates aggregates;
  final Map<String, int> prevByTag;
  final int incomeMinor;
  final int spendingMinor;

  /// False when the server hit its scan ceiling.
  final bool exact;
}

/// Asks `searchTransactions` for the current filter's aggregates, and again for
/// the preceding equally long window. Null when there is no server to ask
/// (signed out, offline, callable not deployed) — the screen then derives
/// everything from the streamed window instead.
///
/// `limit: 1` because no rows are wanted: the aggregates ride the count walk the
/// server does anyway, and the largest expenses come back inside them.
final insightsPayloadProvider = FutureProvider<InsightsPayload?>((ref) async {
  final service = ref.watch(transactionSearchProvider);
  if (service == null) return null;
  final filter = ref.watch(insightsFilterProvider);
  // Same reasoning as [monthToDateTotalsProvider]: refetch when rows appear or
  // disappear, not on every field edit.
  ref.watch(ledgerDataProvider.select((d) => d.transactions.length));
  final range = filter.range ?? RangePreset.thisMonth.range();

  Future<TxnPage> fetch(DateTimeRange window) => service.page(
        insightsCriteria(filter, window),
        limit: 1,
      );

  try {
    final current = await fetch(range);
    final aggregates = current.aggregates;
    if (aggregates == null) return null; // server predates aggregates
    // A missing previous window costs a delta, not the screen.
    Map<String, int> prev = const {};
    try {
      prev = (await fetch(previousWindow(range))).aggregates?.byTag ?? const {};
    } catch (_) {}
    return InsightsPayload(
      aggregates: aggregates,
      prevByTag: prev,
      incomeMinor: current.totals?.incomeMinor ?? 0,
      spendingMinor: current.totals?.spendingMinor ?? 0,
      exact: current.totals?.exact ?? true,
    );
  } catch (_) {
    return null;
  }
});

/// In/out for the calendar month so far — the Activity summary card's own
/// figures, deliberately independent of whatever the list below it is filtered
/// to. The list used to default to a this-month filter purely so this card had
/// something bounded to add up, which made the filter row and the card one
/// control; they are not.
///
/// Null when there is no server to ask; the card then adds up the streamed
/// window itself.
final monthToDateTotalsProvider = FutureProvider<TxnTotals?>((ref) async {
  final service = ref.watch(transactionSearchProvider);
  if (service == null) return null;
  // Re-asks when a transaction is added or removed. An in-place edit doesn't
  // move the count, so the card can lag one edit until the next rebuild —
  // cheaper than a callable round-trip per keystroke-sized change.
  ref.watch(ledgerDataProvider.select((d) => d.transactions.length));
  try {
    final page = await service.page(
        insightsCriteria(const TxnFilters(), RangePreset.thisMonth.range()),
        limit: 1);
    return page.totals;
  } catch (_) {
    return null;
  }
});

/// The filter as the server understands it, over [window].
TxnCriteria insightsCriteria(TxnFilters f, DateTimeRange window) => TxnCriteria(
      tagId: f.tagId,
      accountId: f.accountId,
      from: isoDay(window.start),
      to: isoDay(window.end),
      minMinor: f.minMinor,
      maxMinor: f.maxMinor,
      uncategorized: f.uncategorizedOnly,
      recurring: f.recurringOnly,
      split: f.sharedOnly,
    );

// The Activity stream can cut off mid-month. Fetch a bounded window only when
// it doesn't cover the forecast lookback, without expanding Activity's feed.
final _netWorthHistoryProvider = StreamProvider.autoDispose
    .family<List<LedgerTransaction>, DateTime>((ref, from) {
  final refs = ref.watch(firestoreRefsProvider);
  if (refs == null) return const Stream.empty();
  return refs.transactions
      .where('date', isGreaterThanOrEqualTo: isoDay(from))
      .snapshots(includeMetadataChanges: true)
      .where((snapshot) => !snapshot.metadata.isFromCache)
      .map((snapshot) => [
            for (final doc in snapshot.docs)
              LedgerTransaction.fromMap(doc.id, doc.data()),
          ]);
});

LedgerRepository? _netWorthRepo(Ref ref, LedgerRepository repo, DateTime from) {
  if (!repo.loaded || !repo.hasMoreTransactions) return null;
  final rows = repo.transactions;
  final oldest = rows.reversed
      .where((row) => row.kind != TransactionKind.adjustment)
      .firstOrNull;
  if (oldest != null && oldest.date.isBefore(from)) return null;
  final history = ref.watch(_netWorthHistoryProvider(from)).valueOrNull;
  if (history == null) return null;

  // Balance corrections are streamed separately from the transaction docs.
  final byId = {
    for (final row in history) row.id: row,
    for (final row in rows)
      if (row.kind == TransactionKind.adjustment) row.id: row,
  };
  return InMemoryLedgerRepository(ref.read(ledgerDataProvider).copyWith(
        transactions: byId.values.toList(),
      ));
}

/// Everything the Insights screen renders. Server figures when they are in
/// hand, otherwise derived from the streamed window on this device — the screen
/// reads one shape either way.
final insightsStatsProvider = Provider<Statistics>((ref) {
  final repo = ref.watch(ledgerRepositoryProvider);
  final filter = ref.watch(insightsFilterProvider);
  final range = filter.range ?? RangePreset.thisMonth.range();
  final label = rangeLabel(range);
  final today = recurrenceToday();
  final currentMonth = DateTime(today.year, today.month);
  final netWorthRepo = !filter.narrowsBeyondDates && !range.end.isBefore(currentMonth)
      ? _netWorthRepo(ref, repo, DateTime(today.year,
          today.month - netWorthProjectionHistoryMonths - 1))
      : null;
  final payload = ref.watch(insightsPayloadProvider).valueOrNull;
  if (payload == null) {
    return Statistics.from(repo,
        range: range, filter: filter, rangeLabel: label, netWorthRepo: netWorthRepo);
  }
  return Statistics.fromAggregates(
    repo,
    range: range,
    aggregates: payload.aggregates,
    prevByTag: payload.prevByTag,
    incomeMinor: payload.incomeMinor,
    spendingMinor: payload.spendingMinor,
    rangeLabel: label,
    exact: payload.exact,
    netWorthRepo: netWorthRepo,
  );
});
