import { DateTime } from "luxon";

/** Recurring interval kinds, matching the Dart `RecurringInterval` enum. */
export type Interval = "daily" | "weekly" | "monthly" | "yearly" | "custom";

/** Runaway guard for catch-up loops, matching the Dart `kMaxCatchupOccurrences`. */
export const MAX_CATCHUP_OCCURRENCES = 1000;

/**
 * Computes the next occurrence date strictly after `from`, in the rule's
 * timezone. Deterministic month-end handling: a monthly/yearly rule anchored on
 * day 29–31 falls back to the last valid day of shorter months (never rolls
 * into the next month). `custom` has no computable schedule; it is treated as
 * monthly for totality only — generators must skip custom rules explicitly
 * (mirrors Dart `nextOccurrence`). Pure and unit-tested (see recurrence.test.ts).
 */
export function nextOccurrence(
  from: DateTime,
  interval: Interval,
  anchorDay: number,
  zone = "Asia/Kolkata"
): DateTime {
  const f = from.setZone(zone);
  switch (interval) {
    case "daily":
      return f.plus({ days: 1 }).startOf("day");
    case "weekly":
      return f.plus({ weeks: 1 }).startOf("day");
    case "monthly":
    case "custom": {
      const cand = f.plus({ months: 1 });
      return clampToMonth(cand, anchorDay);
    }
    case "yearly": {
      const cand = f.plus({ years: 1 });
      return clampToMonth(cand, anchorDay);
    }
  }
}

/** Sets the day-of-month to `anchorDay` or the month's last day, whichever is smaller. */
export function clampToMonth(dt: DateTime, anchorDay: number): DateTime {
  const lastDay = dt.daysInMonth ?? 28;
  return dt.set({ day: Math.min(anchorDay, lastDay) }).startOf("day");
}

/**
 * Generates every missed occurrence in (lastRun, today], in order. Used for
 * catch-up when scheduled runs were missed (device offline / app closed).
 * Idempotency is the caller's responsibility via `occurrenceKey`.
 */
export function occurrencesBetween(
  lastRun: DateTime,
  today: DateTime,
  interval: Interval,
  anchorDay: number,
  zone = "Asia/Kolkata"
): DateTime[] {
  const out: DateTime[] = [];
  let cursor = nextOccurrence(lastRun, interval, anchorDay, zone);
  let guard = 0;
  while (cursor <= today.setZone(zone) && guard < MAX_CATCHUP_OCCURRENCES) {
    out.push(cursor);
    cursor = nextOccurrence(cursor, interval, anchorDay, zone);
    guard++;
  }
  return out;
}

/** Stable idempotency key: a rule generates each due date at most once. */
export function occurrenceKey(ruleId: string, dueDate: DateTime): string {
  return `${ruleId}_${dueDate.toISODate()}`;
}

/**
 * Offset-less local ISO string, exactly what the Dart client writes for
 * transaction/rule dates (`DateTime(y, m, d).toIso8601String()` →
 * "2026-07-15T00:00:00.000"). Firestore range queries on `date` compare these
 * lexicographically, so the two writers MUST share this format.
 */
export function localIso(dt: DateTime): string {
  return dt.toFormat("yyyy-MM-dd'T'HH:mm:ss.SSS");
}

/** The stored-rule fields the planner reads (all dates as ISO strings). */
export interface RuleSchedule {
  interval: Interval;
  anchorDay: number;
  /** Watermark of the last generated occurrence, if any. */
  lastGeneratedAt?: string | null;
  /** The stored next due date — the seed for a rule that never generated. */
  nextOccurrence?: string | null;
  endDate?: string | null;
}

/**
 * The occurrence dates a rule owes in (…, today], in order — a faithful port
 * of the Dart client planner (`plannedOccurrences` in
 * lib/data/recurring_catchup.dart), so both paths generate identical ids:
 * - `custom` rules are skipped entirely (no computable schedule);
 * - if the rule has generated before, continue strictly after
 *   `lastGeneratedAt`; otherwise its first due date is the stored
 *   `nextOccurrence` (a fresh rule never retroactively back-fills);
 * - `endDate` and the runaway cap are respected.
 */
export function plannedOccurrences(
  rule: RuleSchedule,
  today: DateTime,
  zone = "Asia/Kolkata"
): DateTime[] {
  if (rule.interval === "custom") return [];
  const end = today.setZone(zone).startOf("day");
  const endDate = rule.endDate
    ? DateTime.fromISO(rule.endDate, { zone }).startOf("day")
    : null;

  let cursor: DateTime;
  if (rule.lastGeneratedAt) {
    cursor = nextOccurrence(
      DateTime.fromISO(rule.lastGeneratedAt, { zone }),
      rule.interval,
      rule.anchorDay,
      zone
    );
  } else if (rule.nextOccurrence) {
    cursor = DateTime.fromISO(rule.nextOccurrence, { zone }).startOf("day");
  } else {
    return []; // a rule with no watermark and no seed owes nothing
  }

  const out: DateTime[] = [];
  let guard = 0;
  while (cursor <= end && guard < MAX_CATCHUP_OCCURRENCES) {
    if (endDate && cursor > endDate) break;
    out.push(cursor);
    cursor = nextOccurrence(cursor, rule.interval, rule.anchorDay, zone);
    guard++;
  }
  return out;
}
