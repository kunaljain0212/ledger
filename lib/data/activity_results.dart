import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../domain/models/ledger_transaction.dart';
import 'firestore/transaction_search.dart';

/// What the Activity list is currently showing, and where it came from.
class ActivityResults {
  const ActivityResults({
    this.rows = const [],
    this.cursor,
    this.loading = false,
    this.loadingMore = false,
    this.degraded = false,
    this.local = true,
    this.totals,
  });

  final List<LedgerTransaction> rows;

  /// Server cursor for the next page; null when the server has no more rows.
  final String? cursor;
  final bool loading;
  final bool loadingMore;

  /// The server stopped scanning early — the rows shown are right, but there may
  /// be more matches it didn't reach.
  final bool degraded;

  /// Figures for every matching row, from the first page. Null in local mode and
  /// on a server that predates them, in which case the screen adds up what it has
  /// and labels it as loaded rather than total.
  final TxnTotals? totals;

  /// True when these results were **not** server-ranked: nobody is signed in, or
  /// the callable is unreachable (it isn't deployed yet, or the device is
  /// offline). The screen then filters the streamed window itself and says so.
  final bool local;

  bool get hasMore => cursor != null;

  ActivityResults copyWith({
    List<LedgerTransaction>? rows,
    String? cursor,
    bool clearCursor = false,
    bool? loading,
    bool? loadingMore,
    bool? degraded,
    bool? local,
    TxnTotals? totals,
  }) =>
      ActivityResults(
        rows: rows ?? this.rows,
        cursor: clearCursor ? null : (cursor ?? this.cursor),
        loading: loading ?? this.loading,
        loadingMore: loadingMore ?? this.loadingMore,
        degraded: degraded ?? this.degraded,
        local: local ?? this.local,
        totals: totals ?? this.totals,
      );
}

/// Runs Activity's filters, sort and paging on the server.
///
/// The screen hands over a [TxnCriteria]; this fetches page one, appends pages on
/// [loadMore], and drops to [ActivityResults.local] when there is no server to
/// ask — in which case the screen filters the streamed window as it always did.
/// Falling back is normal, not exceptional: the callable has to be deployed
/// first.
class ActivityResultsNotifier extends Notifier<ActivityResults> {
  TxnCriteria? _criteria;

  /// Guards against a stale response overwriting a newer request's rows.
  int _generation = 0;

  @override
  ActivityResults build() => const ActivityResults();

  /// Points the list at [criteria], fetching page one. A no-op when the criteria
  /// haven't actually changed, so the screen can call it straight from `build` —
  /// every state write is deferred to a microtask, because mutating a provider
  /// during a build is not allowed.
  void sync(TxnCriteria criteria) {
    if (_criteria == criteria) return;
    _criteria = criteria;
    final generation = ++_generation;
    Future.microtask(() => _fetchFirst(criteria, generation));
  }

  Future<void> _fetchFirst(TxnCriteria criteria, int generation) async {
    if (generation != _generation) return;
    final service = ref.read(transactionSearchProvider);
    if (service == null) {
      state = const ActivityResults(); // local mode
      return;
    }
    state = state.copyWith(loading: true, local: false);
    try {
      final page = await service.page(criteria);
      if (generation != _generation) return;
      state = ActivityResults(
        rows: page.rows,
        cursor: page.nextCursor,
        degraded: page.degraded,
        local: false,
        totals: page.totals,
      );
    } catch (_) {
      if (generation != _generation) return;
      // No server (undeployed callable, offline, signed out mid-flight) → let the
      // screen fall back rather than showing an empty Activity tab.
      state = const ActivityResults();
    }
  }

  Future<void> loadMore() async {
    final criteria = _criteria;
    final cursor = state.cursor;
    final service = ref.read(transactionSearchProvider);
    if (criteria == null || cursor == null || service == null) return;
    if (state.loadingMore) return;
    final generation = _generation;
    state = state.copyWith(loadingMore: true);
    try {
      final page = await service.page(criteria, cursor: cursor);
      if (generation != _generation) return;
      state = ActivityResults(
        rows: [...state.rows, ...page.rows],
        cursor: page.nextCursor,
        degraded: page.degraded,
        local: false,
        // Later pages carry no figures of their own — the first page counted the
        // whole result set already.
        totals: state.totals,
      );
    } catch (_) {
      if (generation != _generation) return;
      state = state.copyWith(loadingMore: false, clearCursor: true);
    }
  }

  /// Re-runs the current criteria — used by pull-to-refresh.
  Future<void> refresh() async {
    final criteria = _criteria;
    if (criteria == null) return;
    await _fetchFirst(criteria, ++_generation);
  }
}

final activityResultsProvider =
    NotifierProvider<ActivityResultsNotifier, ActivityResults>(
        ActivityResultsNotifier.new);
