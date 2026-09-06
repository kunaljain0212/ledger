import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/models/ledger_transaction.dart';
import 'firebase_providers.dart';

/// Activity ordering. Date order groups by day; amount order is a single flat
/// run (day headers would fragment a ranking).
enum TxnSort {
  newest('Newest first', 'date_desc'),
  oldest('Oldest first', 'date_asc'),
  highest('Highest amount first', 'amount_desc'),
  lowest('Lowest amount first', 'amount_asc');

  const TxnSort(this.label, this.wire);
  final String label;

  /// The value the `searchTransactions` callable understands.
  final String wire;

  bool get byAmount => this == highest || this == lowest;
}

/// Everything the Activity screen filters by, in the shape the server expects.
///
/// Sent to `searchTransactions`, which filters and ranks across the user's whole
/// ledger — not the loaded window the app used to filter in memory.
@immutable
class TxnCriteria {
  const TxnCriteria({
    this.q = '',
    this.kind,
    this.tagId,
    this.tagIdsAny = const [],
    this.tagIdsIn = const [],
    this.untaggedIn = false,
    this.accountId,
    this.from,
    this.to,
    this.minMinor,
    this.maxMinor,
    this.uncategorized = false,
    this.recurring = false,
    this.split = false,
    this.sort = TxnSort.newest,
  });

  final String q;

  /// A `TransactionKind` name, or `'split'` — which is not a kind but the
  /// expense entries belonging to a shared expense.
  final String? kind;
  final String? tagId;

  /// Tag ids whose *name* matches [q], resolved on this side because the app
  /// holds every tag synchronously — so a rename can never leave a stale name in
  /// the server's search index.
  final List<String> tagIdsAny;

  /// Restricts to these tag ids (an AND, unlike [tagIdsAny]) — the Insights
  /// hand-off, where one tapped bar can carry several tags.
  final List<String> tagIdsIn;

  /// Include untagged rows alongside [tagIdsIn]: the hand-off's set uses a null
  /// tag id for "Uncategorized".
  final bool untaggedIn;
  final String? accountId;

  /// Inclusive `yyyy-MM-dd` bounds.
  final String? from;
  final String? to;
  final int? minMinor;
  final int? maxMinor;
  final bool uncategorized;
  final bool recurring;
  final bool split;
  final TxnSort sort;

  Map<String, dynamic> toJson({String? cursor, int limit = 50}) => {
        if (q.trim().isNotEmpty) 'q': q.trim(),
        if (kind != null) 'kind': kind,
        if (tagId != null) 'tagId': tagId,
        if (tagIdsAny.isNotEmpty) 'tagIdsAny': tagIdsAny,
        if (tagIdsIn.isNotEmpty) 'tagIdsIn': tagIdsIn,
        if (untaggedIn) 'untaggedIn': true,
        if (accountId != null) 'accountId': accountId,
        if (from != null) 'from': from,
        if (to != null) 'to': to,
        if (minMinor != null) 'minMinor': minMinor,
        if (maxMinor != null) 'maxMinor': maxMinor,
        if (uncategorized) 'uncategorized': true,
        if (recurring) 'recurring': true,
        if (split) 'split': true,
        'sort': sort.wire,
        'cursor': ?cursor,
        'limit': limit,
      };

  @override
  bool operator ==(Object other) =>
      other is TxnCriteria &&
      other.q == q &&
      other.kind == kind &&
      other.tagId == tagId &&
      listEquals(other.tagIdsAny, tagIdsAny) &&
      listEquals(other.tagIdsIn, tagIdsIn) &&
      other.untaggedIn == untaggedIn &&
      other.accountId == accountId &&
      other.from == from &&
      other.to == to &&
      other.minMinor == minMinor &&
      other.maxMinor == maxMinor &&
      other.uncategorized == uncategorized &&
      other.recurring == recurring &&
      other.split == split &&
      other.sort == sort;

  @override
  int get hashCode => Object.hash(
      q,
      kind,
      tagId,
      Object.hashAll(tagIdsAny),
      Object.hashAll(tagIdsIn),
      untaggedIn,
      accountId,
      from,
      to,
      Object.hash(minMinor, maxMinor, uncategorized, recurring, split, sort));
}

/// One page of server-ranked results.
/// The Activity header's figures, over every row matching the criteria — not
/// just the page in hand. The client used to add up the loaded page, which read
/// as a total and wasn't one as soon as there was a second page.
class TxnTotals {
  const TxnTotals({
    required this.count,
    required this.incomeMinor,
    required this.spendingMinor,
    this.exact = true,
  });

  /// Every matching row, including transfers and settlements that move money
  /// without being income or spending.
  final int count;
  final int incomeMinor;
  final int spendingMinor;

  /// False when the server hit its scan ceiling: these are a floor, not a total.
  final bool exact;

  TxnTotals operator +(TxnTotals other) => TxnTotals(
        count: count + other.count,
        incomeMinor: incomeMinor + other.incomeMinor,
        spendingMinor: spendingMinor + other.spendingMinor,
        exact: exact && other.exact,
      );
}

/// One day's in/out, keyed by date in [TxnAggregates.byDay].
class DayFlow {
  const DayFlow(this.incomeMinor, this.spendingMinor);
  final int incomeMinor;
  final int spendingMinor;
}

/// The Insights figures for a criteria set, folded by the server over the same
/// walk that produces [TxnTotals] — so a filtered Insights screen costs the
/// reads it already pays for the header rather than a second pass.
///
/// [byDay] is deliberately day-granular: the client buckets it into days, weeks
/// or months depending on how long the window is.
class TxnAggregates {
  const TxnAggregates({
    this.byTag = const {},
    this.byDay = const {},
    this.largest = const [],
  });

  /// Spend per tag id; untagged rows are keyed [uncategorizedTag].
  final Map<String, int> byTag;
  final Map<DateTime, DayFlow> byDay;

  /// Biggest expenses by this user's own share, largest first.
  final List<LedgerTransaction> largest;

  /// The key the server files untagged spend under (`search.ts`'s `UNCAT`).
  static const uncategorizedTag = '_uncat';
}

class TxnPage {
  const TxnPage({
    required this.rows,
    this.nextCursor,
    this.degraded = false,
    this.totals,
    this.aggregates,
  });

  const TxnPage.empty()
      : rows = const [],
        nextCursor = null,
        degraded = false,
        totals = null,
        aggregates = null;

  final List<LedgerTransaction> rows;

  /// Set on the first page of a result set only; later pages inherit it, and it
  /// is null when the server predates this field.
  final TxnTotals? totals;

  /// The Insights figures for these criteria. First page only, like [totals].
  final TxnAggregates? aggregates;

  /// Null when the server has nothing left to return.
  final String? nextCursor;

  /// True when the server stopped scanning before filling the page: the rows are
  /// correct, but more matches may exist further down. Happens when the criteria
  /// are mostly ones Firestore cannot index (an amount range under date order).
  final bool degraded;

  bool get hasMore => nextCursor != null;
}

/// One page of server-ranked Activity results. An interface so tests (and any
/// future non-Firebase backend) can stand in for the callable.
abstract class TransactionSearchApi {
  Future<TxnPage> page(TxnCriteria criteria, {String? cursor, int limit});
}

/// Calls the `searchTransactions` callable. Throws on any transport or auth
/// failure — callers fall back to filtering what is already streamed.
class TransactionSearchService implements TransactionSearchApi {
  TransactionSearchService(this._functions);
  final FirebaseFunctions _functions;

  @override
  Future<TxnPage> page(TxnCriteria criteria,
      {String? cursor, int limit = 50}) async {
    final result = await _functions
        .httpsCallable('searchTransactions')
        .call<Map<String, dynamic>>(criteria.toJson(cursor: cursor, limit: limit));
    final data = result.data;
    final raw = (data['rows'] as List?) ?? const [];
    return TxnPage(
      rows: [
        for (final row in raw)
          if (row is Map)
            LedgerTransaction.fromMap(
              (row['id'] as String?) ?? '',
              row.cast<String, dynamic>(),
            ),
      ],
      nextCursor: data['nextCursor'] as String?,
      degraded: data['degraded'] as bool? ?? false,
      totals: switch (data['totals']) {
        final Map<Object?, Object?> t => TxnTotals(
            count: (t['count'] as num?)?.toInt() ?? 0,
            incomeMinor: (t['incomeMinor'] as num?)?.toInt() ?? 0,
            spendingMinor: (t['spendingMinor'] as num?)?.toInt() ?? 0,
            exact: t['exact'] as bool? ?? true,
          ),
        // Absent on later pages, and on a server deployed before totals existed.
        _ => null,
      },
      aggregates: switch (data['aggregates']) {
        final Map<Object?, Object?> a => TxnAggregates(
            byTag: {
              for (final e in ((a['byTag'] as Map?) ?? const {}).entries)
                e.key as String: (e.value as num).toInt(),
            },
            byDay: {
              for (final e in ((a['byDay'] as Map?) ?? const {}).entries)
                DateTime.parse(e.key as String): DayFlow(
                  ((e.value as Map)['i'] as num?)?.toInt() ?? 0,
                  ((e.value as Map)['s'] as num?)?.toInt() ?? 0,
                ),
            },
            largest: [
              for (final row in ((a['largest'] as List?) ?? const []))
                if (row is Map)
                  LedgerTransaction.fromMap(
                    (row['id'] as String?) ?? '',
                    row.cast<String, dynamic>(),
                  ),
            ],
          ),
        _ => null,
      },
    );
  }
}

/// Region every callable in this project is deployed to.
const kFunctionsRegion = 'asia-south1';

/// The search service, or null when nobody is signed in (the callable requires
/// an authenticated caller, and without one the app runs on local fixtures).
final transactionSearchProvider = Provider<TransactionSearchApi?>((ref) {
  final uid = ref.watch(authUidProvider);
  if (uid == null) return null;
  return TransactionSearchService(
      FirebaseFunctions.instanceFor(region: kFunctionsRegion));
});

/// Balance corrections live in their own collection (`balanceAdjustments`) and
/// are streamed **in full**, not windowed — so the client merges them into the
/// server's page itself rather than teaching the query about a second source.
/// [FirestoreLedgerSource] already surfaces them as synthetic `adjustment`
/// transactions; this predicate is the Dart twin of the server's `matches`.
bool correctionMatches(LedgerTransaction t, TxnCriteria c) {
  if (c.kind != null && (c.kind == 'split' || c.kind != t.kind.name)) return false;
  if (c.split || c.recurring) return false; // corrections are neither
  final q = c.q.trim().toLowerCase();
  if (q.isNotEmpty) {
    final hit = t.title.toLowerCase().contains(q) ||
        (t.source?.label?.toLowerCase().contains(q) ?? false) ||
        (t.destination?.label?.toLowerCase().contains(q) ?? false) ||
        (t.amountMinor ~/ 100).toString().contains(q) ||
        (t.tagId != null && c.tagIdsAny.contains(t.tagId));
    if (!hit) return false;
  }
  if (c.tagId != null && t.tagId != c.tagId) return false;
  if (c.tagIdsIn.isNotEmpty || c.untaggedIn) {
    final inSet = t.tagId != null && c.tagIdsIn.contains(t.tagId);
    if (!inSet && !(c.untaggedIn && t.tagId == null)) return false;
  }
  final day = DateTime(t.date.year, t.date.month, t.date.day);
  if (c.from != null && day.isBefore(DateTime.parse(c.from!))) return false;
  if (c.to != null && day.isAfter(DateTime.parse(c.to!))) return false;
  if (c.accountId != null &&
      t.source?.accountId != c.accountId &&
      t.destination?.accountId != c.accountId) {
    return false;
  }
  if (c.minMinor != null && t.amountMinor < c.minMinor!) return false;
  if (c.maxMinor != null && t.amountMinor > c.maxMinor!) return false;
  return true;
}

/// Sorts a merged list the way the server ordered its own rows.
void sortLikeServer(List<LedgerTransaction> rows, TxnSort sort) {
  switch (sort) {
    case TxnSort.newest:
      rows.sort((a, b) => b.date.compareTo(a.date));
    case TxnSort.oldest:
      rows.sort((a, b) => a.date.compareTo(b.date));
    case TxnSort.highest:
      rows.sort((a, b) => b.amountMinor.compareTo(a.amountMinor));
    case TxnSort.lowest:
      rows.sort((a, b) => a.amountMinor.compareTo(b.amountMinor));
  }
}
