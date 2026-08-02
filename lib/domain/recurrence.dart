/// Pure recurrence math — a faithful Dart port of `functions/src/recurrence.ts`.
///
/// Kept behaviourally identical to the TypeScript so the (undeployed) Cloud
/// Function and the client-side catch-up compute the **same** occurrence dates
/// and therefore the **same** idempotency keys. See `RecurringCatchupService`
/// for the client path and `docs/ROADMAP.md` for how the two relate.
///
/// Dates are treated as calendar dates in a single timezone (Asia/Kolkata, the
/// zone the Cloud Function uses). India observes a fixed +05:30 offset with no
/// DST, so [recurrenceToday] derives the IST calendar date from UTC exactly,
/// without a timezone package. All occurrences are date-only (midnight, no
/// time component), which mirrors luxon's `startOf("day")`.
library;

import 'enums.dart';

/// Runaway guard for the catch-up loop, matching the TS `guard < 1000`.
const int kMaxCatchupOccurrences = 1000;

/// Strips any time component, yielding a pure calendar date.
DateTime dateOnly(DateTime d) => DateTime(d.year, d.month, d.day);

/// Today's calendar date in Asia/Kolkata (fixed +05:30, no DST).
///
/// [now] is injectable for tests; defaults to the device clock.
DateTime recurrenceToday([DateTime? now]) {
  final ist = (now ?? DateTime.now())
      .toUtc()
      .add(const Duration(hours: 5, minutes: 30));
  return DateTime(ist.year, ist.month, ist.day);
}

/// `yyyy-MM-dd` for a date, matching luxon's `DateTime.toISODate()`.
String isoDate(DateTime d) {
  final y = d.year.toString().padLeft(4, '0');
  final m = d.month.toString().padLeft(2, '0');
  final day = d.day.toString().padLeft(2, '0');
  return '$y-$m-$day';
}

/// Stable idempotency key: a rule generates each due date at most once.
/// Mirrors the TS `occurrenceKey` (`${ruleId}_${dueDate.toISODate()}`).
String occurrenceKey(String ruleId, DateTime dueDate) =>
    '${ruleId}_${isoDate(dueDate)}';

/// The Firestore document id for a generated occurrence, matching the Cloud
/// Function's `t_<occurrenceKey>` so both paths converge on the same doc.
String occurrenceTransactionId(String ruleId, DateTime dueDate) =>
    't_${occurrenceKey(ruleId, dueDate)}';

/// The deterministic shared-expense doc id a recurring shared rule generates for
/// [dueDate], so re-runs never create a duplicate expense.
String sharedOccurrenceId(String ruleId, DateTime dueDate) =>
    occurrenceKey(ruleId, dueDate);

/// The payer's ledger transaction id for a recurring shared occurrence. Mirrors
/// [SharedWriter.createSharedExpense]'s `t_se_<expenseId>`, so the catch-up
/// existence check can guard on it.
String sharedOccurrenceTxnId(String ruleId, DateTime dueDate) =>
    't_se_${sharedOccurrenceId(ruleId, dueDate)}';

/// The next occurrence strictly after [from], as a calendar date.
///
/// Deterministic month-end handling: a monthly/yearly rule anchored on day
/// 29–31 falls back to the last valid day of shorter months (28/29 Feb, 30
/// Apr…), never rolling into the next month. `custom` has no schedule the client
/// can compute, so it is treated as monthly for totality (such rules are skipped
/// by the catch-up planner anyway).
DateTime nextOccurrence(
  DateTime from,
  RecurringInterval interval,
  int anchorDay,
) {
  final f = dateOnly(from);
  switch (interval) {
    // Calendar arithmetic (not Duration): on devices in DST zones, adding
    // Duration(days: 1) across a transition yields 23/25 hours and lands on
    // the wrong calendar day. DateTime(y, m, d + n) normalises correctly.
    case RecurringInterval.daily:
      return DateTime(f.year, f.month, f.day + 1);
    case RecurringInterval.weekly:
      return DateTime(f.year, f.month, f.day + 7);
    case RecurringInterval.monthly:
    case RecurringInterval.custom:
      return _addMonthsClamped(f, 1, anchorDay);
    case RecurringInterval.yearly:
      return _addMonthsClamped(f, 12, anchorDay);
  }
}

/// Adds [months] to [f], then clamps to [anchorDay] or the target month's last
/// valid day, whichever is smaller.
DateTime _addMonthsClamped(DateTime f, int months, int anchorDay) =>
    _clampDay(f.year, f.month + months, anchorDay);

/// The date [year]-[month]-[anchorDay], clamped to the month's last valid day.
/// `DateTime(year, month, 1)` normalises month overflow/underflow (e.g. month 13
/// → next Jan, month 0 → prior Dec), so callers can pass `month ± 1` freely.
DateTime clampDayToMonth(int year, int month, int anchorDay) {
  final base = DateTime(year, month, 1);
  final lastDay = DateTime(base.year, base.month + 1, 0).day;
  return DateTime(base.year, base.month, anchorDay < lastDay ? anchorDay : lastDay);
}

DateTime _clampDay(int year, int month, int anchorDay) =>
    clampDayToMonth(year, month, anchorDay);

/// The first occurrence strictly after [today] — used when creating a fresh
/// rule, so a new schedule never retroactively generates a past entry. For
/// monthly/yearly it starts from this period's anchor and advances only if that
/// date has already passed.
DateTime firstFutureOccurrence(
  DateTime today,
  RecurringInterval interval,
  int anchorDay,
) {
  final t = dateOnly(today);
  DateTime cand = switch (interval) {
    RecurringInterval.daily || RecurringInterval.weekly => t,
    _ => _clampDay(t.year, t.month, anchorDay),
  };
  var guard = 0;
  while (!cand.isAfter(t) && guard < 500) {
    cand = nextOccurrence(cand, interval, anchorDay);
    guard++;
  }
  return cand;
}

/// Every missed occurrence in `(lastRun, today]`, in order. A faithful port of
/// the TS `occurrencesBetween`: the first candidate is `nextOccurrence(lastRun)`
/// and the loop is capped at [kMaxCatchupOccurrences].
List<DateTime> occurrencesBetween(
  DateTime lastRun,
  DateTime today,
  RecurringInterval interval,
  int anchorDay,
) {
  final out = <DateTime>[];
  final end = dateOnly(today);
  var cursor = nextOccurrence(lastRun, interval, anchorDay);
  var guard = 0;
  while (!cursor.isAfter(end) && guard < kMaxCatchupOccurrences) {
    out.add(cursor);
    cursor = nextOccurrence(cursor, interval, anchorDay);
    guard++;
  }
  return out;
}
