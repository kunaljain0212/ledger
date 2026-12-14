/// Pure, testable client-side credit-card statement math.
///
/// Mirrors the (undeployed) `generateStatements` Cloud Function so both paths
/// converge on the **same** statement document id (`<cardId>_<periodStartISO>`)
/// and are therefore idempotent against each other. Statement generation runs
/// client-side on app open in place of the Cloud Function (the project stays on
/// the Spark plan) — see `data/statement_catchup.dart`.
///
/// A statement freezes one billing cycle. For a card with `statementDay` D, a
/// statement is cut on day D of each month; the cycle it freezes runs from the
/// previous statement day up to the day **before** D (periodEnd = statementDate
/// − 1 day). The credit limit never resets. Unsettled statements accept late
/// entries; statements with a full payment or an explicit mark-paid stay closed.
library;

import 'enums.dart';
import 'models/card_statement.dart';
import 'models/ledger_transaction.dart';
import 'recurrence.dart';

bool isCashbackTag(String? name) => name?.trim().toLowerCase() == 'cashback';

/// A statement the client owes but has not yet frozen. Turned into a persisted
/// [CardStatement] by the writer.
class PlannedStatement {
  const PlannedStatement({
    required this.id,
    required this.cardAccountId,
    required this.periodStart,
    required this.periodEnd,
    required this.statementDate,
    required this.dueDate,
    required this.statementMinor,
    required this.includedTxnIds,
    this.openingMinor = 0,
    this.currency = 'INR',
  });

  final String id;
  final String cardAccountId;
  final DateTime periodStart;
  final DateTime periodEnd;

  /// The day the statement is cut (first day of the next cycle).
  final DateTime statementDate;
  final DateTime? dueDate;
  /// Charges from this cycle's transactions **plus** [openingMinor].
  final int statementMinor;
  final List<String> includedTxnIds;

  /// The balance the card already carried when it was set up, folded into this
  /// (the card's first) statement. Display-only breakdown — it is already part
  /// of [statementMinor]. Zero on every later cycle.
  final int openingMinor;
  final String currency;

  CardStatement toStatement() => CardStatement(
        id: id,
        cardAccountId: cardAccountId,
        periodStart: periodStart,
        periodEnd: periodEnd,
        statementMinor: statementMinor,
        openingMinor: openingMinor,
        dueDate: dueDate,
        transactionIds: includedTxnIds,
        currency: currency,
      );
}

/// How much a transaction adds to a card's frozen statement balance.
///
/// A purchase (expense sourced from the card) is a positive charge; refunds
/// and income tagged Cashback and credited to the card reduce it. Bill payments are
/// charges — they are tracked via the statement's `paidMinor`, never counted
/// here (which also keeps them out of the frozen amount). Everything else is 0.
int statementChargeDelta(LedgerTransaction t, String cardAccountId,
    {Set<String> cashbackTagIds = const {}}) {
  final srcOnCard = t.source?.accountId == cardAccountId;
  final dstOnCard = t.destination?.accountId == cardAccountId;
  switch (t.kind) {
    case TransactionKind.expense:
      return srcOnCard ? t.amountMinor : 0;
    case TransactionKind.refund:
      return dstOnCard ? -t.amountMinor : 0;
    case TransactionKind.income:
      return dstOnCard && cashbackTagIds.contains(t.tagId) ? -t.amountMinor : 0;
    case TransactionKind.transfer:
    case TransactionKind.adjustment:
    case TransactionKind.settlement:
      return 0;
  }
}

/// The first day-[day] statement date strictly after [after], month-end aware.
DateTime firstStatementDateAfter(DateTime after, int day) {
  final a = dateOnly(after);
  var y = a.year, m = a.month, guard = 0;
  var cand = clampDayToMonth(y, m, day);
  while (!cand.isAfter(a) && guard < 600) {
    m++;
    if (m > 12) {
      m = 1;
      y++;
    }
    cand = clampDayToMonth(y, m, day);
    guard++;
  }
  return cand;
}

/// Every statement a card owes but has not frozen, oldest cycle first.
///
/// The window starts after the latest already-generated statement (its
/// `periodEnd`), or — for a card with no statements yet — at the cycle
/// containing its earliest transaction, so old empty cycles are never
/// back-filled. Only cycles that have fully closed on or before [today] are
/// generated. [existing] and [cardTxns] must already be scoped to this card;
/// deleted transactions must be excluded by the caller.
///
/// [openingChargeMinor] is the outstanding balance the card already carried when
/// it was added (positive = owed). It is folded into the **first** statement this
/// card ever generates — a card set up mid-cycle owes that balance plus the
/// cycle's charges, and without folding it no payment path could ever clear it.
/// Ignored once the card has any statement, so later cycles are transactions
/// only.
List<PlannedStatement> plannedStatements({
  required String cardAccountId,
  required int statementDay,
  int? dueDay,
  required List<CardStatement> existing,
  required List<LedgerTransaction> cardTxns,
  required DateTime today,
  int openingChargeMinor = 0,
  String currency = 'INR',
  Set<String> cashbackTagIds = const {},
}) {
  if (statementDay <= 0) return const [];
  final end = dateOnly(today);
  final existingIds = existing.map((s) => s.id).toSet();

  DateTime? coveredUntil;
  for (final s in existing) {
    final pe = dateOnly(s.periodEnd);
    if (coveredUntil == null || pe.isAfter(coveredUntil)) coveredUntil = pe;
  }
  DateTime? earliestTxn;
  for (final t in cardTxns) {
    final d = dateOnly(t.date);
    if (earliestTxn == null || d.isBefore(earliestTxn)) earliestTxn = d;
  }

  // Floor: don't regenerate covered cycles; for a fresh card, start at the
  // cycle that contains its first transaction. Day stepping uses calendar
  // arithmetic (DateTime(y, m, d ± 1)), not Duration, to stay DST-safe on
  // devices outside fixed-offset zones.
  final floor = coveredUntil ??
      (earliestTxn == null
          ? null
          : DateTime(earliestTxn.year, earliestTxn.month, earliestTxn.day - 1));
  if (floor == null) return const [];

  final first = firstStatementDateAfter(
      DateTime(floor.year, floor.month, floor.day + 1), statementDay);
  var y = first.year, m = first.month, guard = 0;
  final out = <PlannedStatement>[];
  // Spent on the first cycle this card freezes; every later cycle sees 0.
  // ponytail: a sub-account added with an opening balance *after* that first
  // statement froze is orphaned the same way — add a carry-forward adjustment
  // if that turns out to happen in practice.
  var openingLeft = existing.isEmpty ? openingChargeMinor : 0;

  while (guard < 600) {
    guard++;
    final statementDate = clampDayToMonth(y, m, statementDay);
    if (statementDate.isAfter(end)) break;

    final periodEnd = DateTime(
        statementDate.year, statementDate.month, statementDate.day - 1);
    final prevY = m == 1 ? y - 1 : y;
    final prevM = m == 1 ? 12 : m - 1;
    final periodStart = clampDayToMonth(prevY, prevM, statementDay);
    final id = '${cardAccountId}_${isoDate(periodStart)}';

    if (!existingIds.contains(id)) {
      var amount = 0;
      final included = <String>[];
      for (final t in cardTxns) {
        if (t.statementId != null) continue; // already frozen into a statement
        final d = dateOnly(t.date);
        if (d.isBefore(periodStart) || d.isAfter(periodEnd)) continue;
        final delta = statementChargeDelta(t, cardAccountId,
            cashbackTagIds: cashbackTagIds);
        if (delta == 0) continue;
        amount += delta;
        included.add(t.id);
      }

      // The next day-[dueDay] after the cut, not blindly next month: a card
      // cut on the 12th with dueDay 22 is due the 22nd of the *same* month.
      final dueDate =
          dueDay == null ? null : firstStatementDateAfter(statementDate, dueDay);

      final opening = openingLeft;
      openingLeft = 0;

      out.add(PlannedStatement(
        id: id,
        cardAccountId: cardAccountId,
        periodStart: periodStart,
        periodEnd: periodEnd,
        statementDate: statementDate,
        dueDate: dueDate,
        statementMinor: amount + opening,
        includedTxnIds: included,
        openingMinor: opening,
        currency: currency,
      ));
    }

    m++;
    if (m > 12) {
      m = 1;
      y++;
    }
  }
  return out;
}

/// A payment allocation to a single statement's `paidMinor`.
class StatementAllocation {
  const StatementAllocation(this.statementId, this.amountMinor);
  final String statementId;
  final int amountMinor;
}

/// Splits a payment of [amountMinor] across [unpaidOldestFirst] oldest-first.
///
/// Each statement absorbs up to its remaining balance; the last statement takes
/// any overpayment as advance credit (its `paidMinor` may then exceed the
/// statement amount). Callers pass only statements with a positive remaining
/// balance, ordered oldest cycle first. Returns the non-zero allocations.
List<StatementAllocation> splitPaymentOldestFirst(
  List<CardStatement> unpaidOldestFirst,
  int amountMinor,
) {
  if (amountMinor <= 0 || unpaidOldestFirst.isEmpty) return const [];
  var remaining = amountMinor;
  final out = <StatementAllocation>[];
  for (var i = 0; i < unpaidOldestFirst.length; i++) {
    if (remaining <= 0) break;
    final s = unpaidOldestFirst[i];
    final owed = s.remaining.minorUnits;
    if (owed <= 0) continue;
    final isLast = i == unpaidOldestFirst.length - 1;
    final take = isLast ? remaining : (remaining < owed ? remaining : owed);
    out.add(StatementAllocation(s.id, take));
    remaining -= take;
  }
  return out;
}
