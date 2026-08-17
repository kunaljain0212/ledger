import '../core/money/money.dart';
import '../domain/enums.dart';
import '../domain/models/account.dart';
import '../domain/models/card_statement.dart';
import '../domain/models/ledger_transaction.dart';
import '../domain/models/recurring_rule.dart';
import '../domain/models/tag.dart';
import '../domain/recurrence.dart'
    show dateOnly, kMaxCatchupOccurrences, nextOccurrence, recurrenceToday;
import 'firestore/transaction_writer.dart' show TransactionWriter;
import 'ledger_data.dart';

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
    if (subs.isEmpty) return Money.zeroINR;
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
    if (subs.isEmpty) return Money.zeroINR;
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

/// Net spend per tag id (expenses − refunds) for [txns]. Untagged entries land
/// under `_uncat`. Shared expenses count the user's own share only.
Map<String, int> _spendByTag(Iterable<LedgerTransaction> txns) {
  final byTag = <String, int>{};
  for (final t in txns) {
    if (t.kind == TransactionKind.expense) {
      byTag.update(t.tagId ?? '_uncat', (v) => v + t.analyticsMinor,
          ifAbsent: () => t.analyticsMinor);
    } else if (t.kind == TransactionKind.refund) {
      byTag.update(t.tagId ?? '_uncat', (v) => v - t.amountMinor,
          ifAbsent: () => -t.amountMinor);
    }
  }
  return byTag;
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
class Statistics {
  Statistics({
    required this.summary,
    required this.tagSpends,
    required this.months,
    required this.largest,
    required this.avgDailyMinor,
    required this.daysRecorded,
    required this.cardUtilPct,
    required this.cardLimitMinor,
    this.upcoming = const [],
    this.periodLabel = 'This month',
  });

  final NetWorthSummary summary;
  final List<TagSpend> tagSpends;
  final List<MonthFlow> months;
  final List<LedgerTransaction> largest;
  final int avgDailyMinor;
  final int daysRecorded;
  final int cardUtilPct;
  final int cardLimitMinor;

  /// Recurring expense occurrences still due between today and the end of the
  /// window, soonest first — spend that is already committed.
  final List<UpcomingCharge> upcoming;

  /// Human label for the selected window ("This month", "6 months", …).
  final String periodLabel;

  int get spendTotalMinor =>
      tagSpends.fold(0, (s, t) => s + t.minor);

  int get upcomingTotalMinor => upcoming.fold(0, (s, u) => s + u.minor);

  static const _palette = [
    0xFF1F5D3F, 0xFF2A4A7C, 0xFF8A5A12, 0xFF6B3F6B, 0xFF31558A, 0xFF9C4630,
  ];

  /// How many ranked tags the spending card shows before folding the tail into
  /// the expandable "Other" row.
  static const topTagCount = 5;

  /// Neutral grey for tags below the fold and for the Other row itself.
  static const otherColorArgb = 0xFF8A8D84;

  factory Statistics.from(
    LedgerRepository repo, {
    required DateTime month,
    DateTime? startMonth,
    String periodLabel = 'This month',
    DateTime? now,
  }) {
    final lo = NetWorthSummary.monthIndex(startMonth ?? month);
    final hi = NetWorthSummary.monthIndex(month);
    final summary =
        NetWorthSummary.from(repo, month: month, startMonth: startMonth);
    final inMonth = repo.transactions.where((t) {
      final ym = NetWorthSummary.monthIndex(t.date);
      return ym >= lo && ym <= hi;
    }).toList();

    // Spending by tag (expenses − refunds per tag), ranked. Every tag is
    // returned; the screen shows the top few and folds the tail into an
    // expandable "Other" row, so the tail is always inspectable.
    final byTag = _spendByTag(inMonth);
    // The equally long window immediately before this one, for the per-tag
    // change. A tag missing here is new, not down 100%.
    final span = hi - lo + 1;
    final prevByTag = _spendByTag(repo.transactions.where((t) {
      final ym = NetWorthSummary.monthIndex(t.date);
      return ym >= lo - span && ym <= hi - span;
    }));
    final ranked = byTag.entries
        .where((e) => e.value > 0)
        .toList()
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

    // Income vs spending for the trailing 6 months.
    final months = <MonthFlow>[];
    const abbr = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    for (var i = 5; i >= 0; i--) {
      final m = DateTime(month.year, month.month - i);
      var inc = 0, spd = 0;
      for (final t in repo.transactions) {
        if (t.date.year != m.year || t.date.month != m.month) continue;
        if (t.kind == TransactionKind.income) inc += t.amountMinor;
        if (t.kind == TransactionKind.expense) spd += t.analyticsMinor;
        if (t.kind == TransactionKind.refund) spd -= t.amountMinor;
      }
      months.add(MonthFlow(abbr[m.month - 1], inc, spd));
    }

    // Largest expenses this month (by my share for shared expenses).
    final largest = inMonth.where((t) => t.kind == TransactionKind.expense).toList()
      ..sort((a, b) => b.analyticsMinor.compareTo(a.analyticsMinor));

    // Average daily spend over elapsed calendar days in the window (up to
    // today for the current month), not just days with a recorded transaction.
    final today = recurrenceToday(now);
    final winStart = DateTime((startMonth ?? month).year, (startMonth ?? month).month);
    final winEnd = DateTime(month.year, month.month + 1, 0); // last day of hi month
    final effEnd = winEnd.isAfter(today) ? today : winEnd;
    final daysRecorded = effEnd.isBefore(winStart) ? 0 : effEnd.difference(winStart).inDays + 1;
    final avgDaily = daysRecorded == 0
        ? 0
        : (summary.monthSpending.minorUnits / daysRecorded).round();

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
      summary: summary,
      tagSpends: tagSpends,
      months: months,
      largest: largest.take(3).toList(),
      avgDailyMinor: avgDaily,
      daysRecorded: daysRecorded,
      cardUtilPct: util,
      cardLimitMinor: cardLimit,
      upcoming: upcoming,
      periodLabel: periodLabel,
    );
  }
}
