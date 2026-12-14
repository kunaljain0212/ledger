import 'package:flutter/material.dart' show DateTimeRange;

import '../core/money/money.dart';
import '../domain/enums.dart';
import '../domain/models/account.dart';
import '../domain/models/card_statement.dart';
import '../domain/models/ledger_transaction.dart';
import '../domain/models/recurring_rule.dart';
import '../domain/models/tag.dart';
import '../domain/txn_filters.dart';
import '../domain/recurrence.dart'
    show dateOnly, kMaxCatchupOccurrences, nextOccurrence, recurrenceToday;
import 'firestore/transaction_search.dart' show TxnAggregates;
import 'firestore/transaction_writer.dart' show TransactionWriter;
import 'ledger_data.dart';
import 'net_worth_projection.dart';

/// Abstraction over the ledger data source. The UI depends only on this
/// interface; it is backed by a live Firestore snapshot (see
/// `data/firestore/firestore_ledger_source.dart`) or, in tests/dev without
/// Firebase, the in-memory design fixtures.
abstract interface class LedgerRepository {
  bool get loaded;

  /// True when older transactions remain beyond the loaded window (paging).
  bool get hasMoreTransactions;
  List<Account> get accounts;

  /// Archived accounts (hidden from the active list), for the restore view.
  List<Account> get archivedAccounts;
  List<SubAccount> get subAccounts;
  List<Tag> get tags;
  List<LedgerTransaction> get transactions;
  List<RecurringRule> get recurringRules;
  List<CardStatement> get statements;

  List<SubAccount> subsOf(String accountId);
  Account? accountById(String id);
  Tag? tagById(String? id);
  SubAccount? subById(String? id);

  /// Derived current balance of an account = sum of its sub-account balances.
  Money accountBalance(String accountId);

  /// Reconstructed balance of [accountId] as at end-of-day [asOf], by walking
  /// current balances back over every transaction dated after [asOf]. Balance
  /// corrections surface as dated `adjustment` transactions, so they are folded
  /// in too — the as-on figure matches what the account actually read then.
  Money accountBalanceAsOf(String accountId, DateTime asOf);

  /// Transactions whose source or destination touches [accountId].
  List<LedgerTransaction> transactionsForAccount(String accountId);

  /// Statements for a card, newest cycle first.
  List<CardStatement> statementsForCard(String cardAccountId);

  /// How many (non-deleted) transactions reference [tagId].
  int tagUsageCount(String tagId);
}

/// Reads a [LedgerData] snapshot synchronously. Backs both the local fixture
/// mode and the Firestore-synced mode (the Firestore source just replaces the
/// [LedgerData] the repository wraps).
class InMemoryLedgerRepository implements LedgerRepository {
  InMemoryLedgerRepository(this._data);
  final LedgerData _data;

  @override
  bool get loaded => _data.loaded;

  @override
  bool get hasMoreTransactions => _data.hasMoreTransactions;

  @override
  List<Account> get accounts =>
      [..._data.accounts.where((a) => !a.archived)]..sort((a, b) => a.sortOrder.compareTo(b.sortOrder));

  @override
  List<Account> get archivedAccounts =>
      [..._data.accounts.where((a) => a.archived)]..sort((a, b) => a.sortOrder.compareTo(b.sortOrder));

  @override
  List<SubAccount> get subAccounts => List.unmodifiable(_data.subAccounts);

  @override
  List<Tag> get tags =>
      [..._data.tags.where((t) => !t.archived)]..sort((a, b) => a.sortOrder.compareTo(b.sortOrder));

  @override
  List<LedgerTransaction> get transactions =>
      [..._data.transactions.where((t) => !t.deleted)]..sort(_byDayThenCreated);

  /// Newest calendar day first; within a day, newest *creation* time first.
  /// The `date` field only sometimes carries a time-of-day (a date-picked entry
  /// is stored at midnight), so sorting on it alone leaves same-day rows in an
  /// arbitrary order. `createdAt` (falling back to `date`) restores add-order.
  static int _byDayThenCreated(LedgerTransaction a, LedgerTransaction b) {
    final dayA = DateTime(a.date.year, a.date.month, a.date.day);
    final dayB = DateTime(b.date.year, b.date.month, b.date.day);
    final byDay = dayB.compareTo(dayA);
    if (byDay != 0) return byDay;
    return (b.createdAt ?? b.date).compareTo(a.createdAt ?? a.date);
  }

  @override
  List<RecurringRule> get recurringRules => List.unmodifiable(_data.recurringRules);

  @override
  List<CardStatement> get statements => List.unmodifiable(_data.statements);

  @override
  List<SubAccount> subsOf(String accountId) =>
      [..._data.subAccounts.where((s) => s.accountId == accountId && !s.archived)]
        ..sort((a, b) => a.sortOrder.compareTo(b.sortOrder));

  @override
  Account? accountById(String id) =>
      _data.accounts.where((a) => a.id == id).firstOrNull;

  @override
  Tag? tagById(String? id) =>
      id == null ? null : _data.tags.where((t) => t.id == id).firstOrNull;

  @override
  SubAccount? subById(String? id) =>
      id == null ? null : _data.subAccounts.where((s) => s.id == id).firstOrNull;

  @override
  Money accountBalance(String accountId) {
    // Includes archived sub-accounts deliberately: archiving hides a sub from
    // pickers/lists but its money is still real, so dropping it here would
    // silently understate account totals and net worth (ledger integrity).
    final subs =
        _data.subAccounts.where((s) => s.accountId == accountId).toList();
    if (subs.isEmpty) return Money.zero;
    var total = 0;
    final currency = subs.first.currency;
    for (final s in subs) {
      total += s.currentBalanceMinor;
    }
    return Money(total, currency: currency);
  }

  @override
  Money accountBalanceAsOf(String accountId, DateTime asOf) {
    final subs =
        _data.subAccounts.where((s) => s.accountId == accountId).toList();
    if (subs.isEmpty) return Money.zero;
    var total = 0;
    for (final s in subs) {
      total += s.currentBalanceMinor;
    }
    for (final t in transactions) {
      final day = DateTime(t.date.year, t.date.month, t.date.day);
      if (!day.isAfter(asOf)) continue; // keep effects on/before asOf
      for (final e in TransactionWriter.balanceDeltas(t).entries) {
        if (e.key.accountId == accountId) total -= e.value; // reverse it out
      }
    }
    return Money(total, currency: subs.first.currency);
  }

  @override
  List<LedgerTransaction> transactionsForAccount(String accountId) =>
      transactions
          .where((t) =>
              t.source?.accountId == accountId ||
              t.destination?.accountId == accountId)
          .toList();

  @override
  List<CardStatement> statementsForCard(String cardAccountId) =>
      [..._data.statements.where((s) => s.cardAccountId == cardAccountId)]
        ..sort((a, b) => b.periodEnd.compareTo(a.periodEnd));

  @override
  int tagUsageCount(String tagId) =>
      transactions.where((t) => t.tagId == tagId).length;
}

/// A snapshot of the headline figures shown on Home and Statistics.
///
/// Net worth = assets − credit-card outstanding. Available credit is never
/// counted. Transfers and adjustments are excluded from income/spending.
class NetWorthSummary {
  const NetWorthSummary({
    required this.assets,
    required this.liabilities,
    required this.monthIncome,
    required this.monthSpending,
  });

  final Money assets;
  final Money liabilities; // positive magnitude of debt
  final Money monthIncome;
  final Money monthSpending;

  /// Inclusive month index (year*12 + month-1) used for range membership.
  static int monthIndex(DateTime d) => d.year * 12 + (d.month - 1);

  Money get netWorth =>
      Money(assets.minorUnits - liabilities.minorUnits, currency: assets.currency);
  Money get cashFlow => Money(
      monthIncome.minorUnits - monthSpending.minorUnits,
      currency: assets.currency);

  int get savingsRatePct => monthIncome.minorUnits <= 0
      ? 0
      : (((monthIncome.minorUnits - monthSpending.minorUnits) /
                  monthIncome.minorUnits) *
              100)
          .round();

  /// Point-in-time assets/liabilities plus income/spending summed over the
  /// inclusive month range `[startMonth ?? month, month]`. [startMonth] equal to
  /// [month] (the default) yields a single-month summary.
  factory NetWorthSummary.from(
    LedgerRepository repo, {
    required DateTime month,
    DateTime? startMonth,
  }) {
    final lo = monthIndex(startMonth ?? month);
    final hi = monthIndex(month);
    var assets = 0;
    var liab = 0;
    for (final a in repo.accounts) {
      if (!a.includeInNetWorth) continue;
      final bal = repo.accountBalance(a.id).minorUnits;
      if (a.isLiability) {
        // A liability's stored balance is negative when money is owed. Negate
        // (never abs) so a card in credit — positive balance — contributes a
        // *negative* liability, i.e. adds to net worth instead of subtracting.
        liab += -bal;
      } else {
        assets += bal;
      }
    }
    var income = 0, spending = 0;
    for (final t in repo.transactions) {
      final ym = monthIndex(t.date);
      if (ym < lo || ym > hi) continue;
      if (!t.countsInAnalytics) continue;
      switch (t.kind) {
        case TransactionKind.income:
          income += t.amountMinor;
        case TransactionKind.expense:
          spending += t.analyticsMinor; // own share for shared expenses
        case TransactionKind.refund:
          spending -= t.amountMinor; // refunds reduce spending
        default:
          break;
      }
    }
    return NetWorthSummary(
      assets: Money(assets),
      liabilities: Money(liab),
      monthIncome: Money(income),
      monthSpending: Money(spending),
    );
  }
}

/// A ranked spending slice for the statistics tag breakdown.
class TagSpend {
  const TagSpend(this.label, this.minor, this.colorArgb, this.tagIds,
      {this.prevMinor = 0});
  final String label;
  final int minor;
  final int colorArgb;
  final Set<String?> tagIds;

  /// The same tag's spend in the window immediately before this one (0 when the
  /// tag is new), so a row can show whether it is drifting up or down.
  final int prevMinor;
}

/// A recurring expense occurrence that is committed but not yet recorded —
/// one row of the "still to come" projection.
class UpcomingCharge {
  const UpcomingCharge(this.ruleId, this.title, this.date, this.minor);
  final String ruleId;
  final String title;
  final DateTime date;

  /// This user's share of the occurrence (see [Statistics.from] for how split
  /// rules are apportioned).
  final int minor;
}

/// One month's in/out totals for the income-vs-spending chart.
class MonthFlow {
  const MonthFlow(this.label, this.incomeMinor, this.spendingMinor);
  final String label;
  final int incomeMinor;
  final int spendingMinor;
}
/// All statistics derived from the canonical transactions + balances — no
/// hardcoded figures. Analytics rules: transfers and corrections excluded;
/// card purchases counted on purchase date; card payments (transfers) not
/// counted again; refunds reduce spending in their period.
///
/// Two factories, one shape: [Statistics.from] derives everything on this device
/// (fixtures, signed out, offline), [Statistics.fromAggregates] takes the flow
/// figures the server folded over the whole matching set. The screen cannot tell
/// which it got — which is the point, because only the server sees past the
/// streamed transaction window.
class Statistics {
  Statistics({
    required this.summary,
    required this.tagSpends,
    required this.months,
    required this.netWorthSeries,
    this.netWorthProjection = const [],
    required this.buckets,
    required this.largest,
    required this.incomeMinor,
    required this.spendingMinor,
    required this.daysRecorded,
    required this.cardUtilPct,
    required this.cardLimitMinor,
    this.upcoming = const [],
    this.rangeLabel = 'This month',
    this.exact = true,
  });

  /// Point-in-time assets/liabilities. A *position*, so it ignores the filters —
  /// the Insights screen hides the cards built on it when the filter narrows
  /// past a date window.
  final NetWorthSummary summary;

  final List<TagSpend> tagSpends;

  /// Trailing six calendar months, unfiltered — the net-worth sparkline walks
  /// backwards from today's position and would be nonsense over a filtered
  /// subset of the ledger.
  final List<MonthFlow> months;

  /// Net worth at the close of each of [months] — end of month, or today for
  /// the month still running — reconstructed from account balances. Rows dated
  /// after that point (a salary booked ahead for tomorrow) are reversed out, so
  /// a future entry lifts today's headline but never the history.
  final List<int> netWorthSeries;

  /// Quarterly estimates anchored at today's reconstructed net worth.
  final List<NetWorthProjectionPoint> netWorthProjection;

  /// The filtered flow series for the income-vs-spending chart, bucketed by day,
  /// week or month depending on how long the window is.
  final List<MonthFlow> buckets;

  final List<LedgerTransaction> largest;

  /// Income and spending inside the window, after filters.
  final int incomeMinor;
  final int spendingMinor;

  /// Elapsed days in the window (capped at today), so the average is per day of
  /// the period rather than per day with a transaction.
  final int daysRecorded;

  final int cardUtilPct;
  final int cardLimitMinor;

  /// Recurring expense occurrences still due between today and the end of the
  /// window, soonest first — spend that is already committed.
  final List<UpcomingCharge> upcoming;

  /// Human label for the selected window ("This month", "15 Aug – 28 Aug", …).
  final String rangeLabel;

  /// False when the server stopped counting at its scan ceiling: the figures are
  /// a floor, and the screen says so rather than quoting them flat.
  final bool exact;

  int get spendTotalMinor => spendingMinor;

  int get avgDailyMinor =>
      daysRecorded == 0 ? 0 : (spendingMinor / daysRecorded).round();

  /// Share of income kept, over the window. Negative spending (a net refund)
  /// can push this past 100, which is honest.
  int get savingsRatePct => incomeMinor <= 0
      ? 0
      : (((incomeMinor - spendingMinor) / incomeMinor) * 100).round();

  int get upcomingTotalMinor => upcoming.fold(0, (s, u) => s + u.minor);

  static const _palette = [
    0xFF1F5D3F, 0xFF2A4A7C, 0xFF8A5A12, 0xFF6B3F6B, 0xFF31558A, 0xFF9C4630,
  ];

  /// How many ranked tags the spending card shows before folding the tail into
  /// the expandable "Other" row.
  static const topTagCount = 5;

  /// Neutral grey for tags below the fold and for the Other row itself.
  static const otherColorArgb = 0xFF8A8D84;

  /// Everything derived on this device: the rows inside [range] that pass
  /// [filter], out of the streamed transaction window.
  ///
  /// That window is the ceiling here — a range reaching further back than the
  /// rows loaded on this device under-reports, which is exactly why the signed-in
  /// path goes through [Statistics.fromAggregates] instead.
  factory Statistics.from(
    LedgerRepository repo, {
    required DateTimeRange range,
    TxnFilters filter = const TxnFilters(),
    String rangeLabel = 'This month',
    DateTime? now,
    LedgerRepository? netWorthRepo,
  }) {
    final windowed = filter.copyWith(range: () => range);
    final flow = LocalFlow();
    final rows = <LedgerTransaction>[];
    for (final t in repo.transactions) {
      if (!windowed.matches(t)) continue;
      rows.add(t);
      flow.add(t);
    }
    final prev = filter.copyWith(range: () => previousWindow(range));
    final prevFlow = LocalFlow();
    for (final t in repo.transactions) {
      if (prev.matches(t)) prevFlow.add(t);
    }
    final largest = rows
        .where((t) => t.kind == TransactionKind.expense)
        .toList()
      ..sort((a, b) => b.analyticsMinor.compareTo(a.analyticsMinor));

    return Statistics._build(
      repo,
      range: range,
      rangeLabel: rangeLabel,
      byTag: flow.byTag,
      prevByTag: prevFlow.byTag,
      byDay: {
        for (final e in flow.byDay.entries) e.key: (e.value.$1, e.value.$2),
      },
      largest: largest.take(3).toList(),
      incomeMinor: flow.incomeMinor,
      spendingMinor: flow.spendingMinor,
      now: now,
      netWorthRepo: netWorthRepo,
    );
  }

  /// The flow figures as the server counted them, over every matching row rather
  /// than the streamed window. Stock figures (net worth, card utilisation) and
  /// the committed-spend projection still come from [repo] — they are positions,
  /// not sums over transactions.
  factory Statistics.fromAggregates(
    LedgerRepository repo, {
    required DateTimeRange range,
    required TxnAggregates aggregates,
    required Map<String, int> prevByTag,
    required int incomeMinor,
    required int spendingMinor,
    String rangeLabel = 'This month',
    bool exact = true,
    DateTime? now,
    LedgerRepository? netWorthRepo,
  }) =>
      Statistics._build(
        repo,
        range: range,
        rangeLabel: rangeLabel,
        byTag: aggregates.byTag,
        prevByTag: prevByTag,
        byDay: {
          for (final e in aggregates.byDay.entries)
            e.key: (e.value.incomeMinor, e.value.spendingMinor),
        },
        largest: aggregates.largest,
        incomeMinor: incomeMinor,
        spendingMinor: spendingMinor,
        exact: exact,
        now: now,
        netWorthRepo: netWorthRepo,
      );

  /// The half both factories share: ranking, bucketing and the stock figures.
  factory Statistics._build(
    LedgerRepository repo, {
    required DateTimeRange range,
    required String rangeLabel,
    required Map<String, int> byTag,
    required Map<String, int> prevByTag,
    required Map<DateTime, (int, int)> byDay,
    required List<LedgerTransaction> largest,
    required int incomeMinor,
    required int spendingMinor,
    bool exact = true,
    DateTime? now,
    LedgerRepository? netWorthRepo,
  }) {
    // Spending by tag, ranked. Every tag is returned; the screen shows the top
    // few and folds the tail into an expandable "Other" row, so the tail is
    // always inspectable.
    final ranked = byTag.entries.where((e) => e.value > 0).toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final tagSpends = [
      for (final (i, e) in ranked.indexed)
        TagSpend(
            e.key == '_uncat'
                ? 'Uncategorized'
                : (repo.tagById(e.key)?.name ?? 'Uncategorized'),
            e.value,
            // Ranks below the fold share the neutral grey the Other row uses —
            // reusing palette hues would read as a repeat of a top tag.
            i < topTagCount ? _palette[i] : otherColorArgb,
            {e.key == '_uncat' ? null : e.key},
            prevMinor: prevByTag[e.key] ?? 0),
    ];

    // The net-worth sparkline's own series: trailing six calendar months of
    // unfiltered flow, ending at the selected month or today.
    final today = recurrenceToday(now);
    final currentMonth = DateTime(today.year, today.month);
    final selectedMonth = DateTime(range.end.year, range.end.month);
    final anchor = selectedMonth.isAfter(currentMonth) ? currentMonth : selectedMonth;
    final positionRepo = netWorthRepo ?? repo;
    final transactions = positionRepo.transactions;
    final months = <MonthFlow>[];
    for (var i = 5; i >= 0; i--) {
      final m = DateTime(anchor.year, anchor.month - i);
      var inc = 0, spd = 0;
      for (final t in transactions) {
        if (t.date.year != m.year || t.date.month != m.month) continue;
        if (t.kind == TransactionKind.income) inc += t.amountMinor;
        if (t.kind == TransactionKind.expense) spd += t.analyticsMinor;
        if (t.kind == TransactionKind.refund) spd -= t.amountMinor;
      }
      months.add(MonthFlow(_monthAbbr[m.month - 1], inc, spd));
    }

    // Liabilities are stored negative, so net worth is just the sum of every
    // counted account's balance.
    final includedAccountIds = {
      for (final account in positionRepo.accounts)
        if (account.includeInNetWorth) account.id,
    };
    final netWorthSeries = <int>[
      for (var i = 5; i >= 0; i--)
        () {
          final monthEnd = DateTime(anchor.year, anchor.month - i + 1, 0);
          final asOf = monthEnd.isAfter(today) ? today : monthEnd;
          var total = 0;
          for (final accountId in includedAccountIds) {
            total += positionRepo.accountBalanceAsOf(accountId, asOf).minorUnits;
          }
          return total;
        }(),
    ];
    final netWorthProjection = anchor == currentMonth
        ? projectNetWorth(
            currentMonth: currentMonth,
            currentMinor: netWorthSeries.last,
            accountIds: includedAccountIds,
            transactions: transactions,
            hasMoreTransactions: positionRepo.hasMoreTransactions,
          )
        : const <NetWorthProjectionPoint>[];

    // Average daily spend over elapsed calendar days, including days without
    // a recorded transaction.
    final winStart = dayStart(range.start);
    final winEnd = dayStart(range.end);
    final effEnd = winEnd.isAfter(today) ? today : winEnd;
    final daysRecorded =
        effEnd.isBefore(winStart) ? 0 : effEnd.difference(winStart).inDays + 1;

    // Aggregate card utilisation across all card accounts.
    var cardOutstanding = 0, cardLimit = 0;
    for (final a in repo.accounts) {
      if (!a.isCard) continue;
      // Outstanding = −balance (card debt is stored negative). A card in
      // credit (positive balance) owes nothing — clamp at 0, never abs(),
      // so it can't inflate utilisation.
      final outstanding = -repo.accountBalance(a.id).minorUnits;
      cardOutstanding += outstanding > 0 ? outstanding : 0;
      cardLimit += a.card?.limitMinor ?? 0;
    }
    final util = cardLimit == 0 ? 0 : (cardOutstanding / cardLimit * 100).round();

    // Committed spend: recurring expense occurrences still due between today
    // and the end of the window. Occurrences dated before today are included
    // too — a rule whose next date has passed hasn't been generated yet, so it
    // is still money owed, not money spent.
    final upcoming = <UpcomingCharge>[];
    for (final r in repo.recurringRules) {
      if (r.kind != TransactionKind.expense) continue;
      if (r.state == RecurringState.paused || r.state == RecurringState.ended) {
        continue;
      }
      // ponytail: non-equal splits (percent/exact) are apportioned as equal
      // because the split share needs the signed-in uid, which this pure
      // derivation has no access to. Thread the uid in if precision matters.
      final share = r.splitParticipants.isEmpty
          ? r.amountMinor
          : r.amountMinor ~/ r.splitParticipants.length;
      var cursor = dateOnly(r.nextOccurrence);
      var guard = 0;
      while (!cursor.isAfter(winEnd) && guard < kMaxCatchupOccurrences) {
        if (r.endDate != null && cursor.isAfter(dateOnly(r.endDate!))) break;
        upcoming.add(UpcomingCharge(r.id, r.title, cursor, share));
        cursor = nextOccurrence(cursor, r.interval, r.anchorDay);
        guard++;
      }
    }
    upcoming.sort((a, b) => a.date.compareTo(b.date));

    return Statistics(
      summary: NetWorthSummary.from(repo,
          month: DateTime(range.end.year, range.end.month),
          startMonth: DateTime(range.start.year, range.start.month)),
      tagSpends: tagSpends,
      months: months,
      netWorthSeries: netWorthSeries,
      netWorthProjection: netWorthProjection,
      buckets: flowBuckets(range, byDay),
      largest: largest,
      incomeMinor: incomeMinor,
      spendingMinor: spendingMinor,
      daysRecorded: daysRecorded,
      cardUtilPct: util,
      cardLimitMinor: cardLimit,
      upcoming: upcoming,
      rangeLabel: rangeLabel,
      exact: exact,
    );
  }
}

const _monthAbbr = [
  'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
  'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
];

/// Buckets a day-granular flow series into something a dozen-odd bars wide: days
/// for a short window, weeks for a season, months beyond that. Empty buckets are
/// kept, so a gap in spending reads as a gap and not as a shorter period.
List<MonthFlow> flowBuckets(
    DateTimeRange range, Map<DateTime, (int income, int spending)> byDay) {
  final start = dayStart(range.start);
  final end = dayStart(range.end);
  final days = end.difference(start).inDays + 1;
  if (days <= 0) return const [];

  String label(DateTime d) => days <= 14
      ? '${d.day}'
      : days <= 126
          ? '${d.day} ${_monthAbbr[d.month - 1]}'
          : _monthAbbr[d.month - 1];

  // One bar per day, per week, or per calendar month — a fortnight of days, a
  // season of weeks, anything longer in months. Thirty-odd day bars on a phone
  // are three pixels wide and tell you nothing.
  DateTime bucketOf(DateTime d) {
    if (days <= 14) return d;
    if (days <= 126) {
      return d.subtract(Duration(days: d.difference(start).inDays % 7));
    }
    return DateTime(d.year, d.month);
  }

  final order = <DateTime>[];
  for (var d = start; !d.isAfter(end);) {
    final b = bucketOf(d);
    if (order.isEmpty || order.last != b) order.add(b);
    d = days <= 126
        ? d.add(const Duration(days: 1))
        : DateTime(d.year, d.month + 1);
  }

  final sums = <DateTime, (int, int)>{};
  for (final e in byDay.entries) {
    final b = bucketOf(dayStart(e.key));
    final cur = sums[b] ?? (0, 0);
    sums[b] = (cur.$1 + e.value.$1, cur.$2 + e.value.$2);
  }
  return [
    for (final b in order)
      MonthFlow(label(b), sums[b]?.$1 ?? 0, sums[b]?.$2 ?? 0),
  ];
}
