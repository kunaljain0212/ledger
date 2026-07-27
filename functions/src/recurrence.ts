import { DateTime } from "luxon";

/** Recurring interval kinds, matching the Dart `RecurringInterval` enum. */
export type Interval = "daily" | "weekly" | "monthly" | "yearly";

/**
 * Computes the next occurrence date strictly after `from`, in the rule's
 * timezone. Deterministic month-end handling: a monthly/yearly rule anchored on
 * day 29–31 falls back to the last valid day of shorter months (never rolls
 * into the next month). Pure and unit-tested (see recurrence.test.ts).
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
    case "monthly": {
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
function clampToMonth(dt: DateTime, anchorDay: number): DateTime {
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
  while (cursor <= today.setZone(zone) && guard < 1000) {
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
