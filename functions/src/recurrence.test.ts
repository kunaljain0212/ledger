import { DateTime } from "luxon";
import { nextOccurrence, occurrencesBetween, occurrenceKey } from "./recurrence";

const zone = "Asia/Kolkata";
const d = (iso: string) => DateTime.fromISO(iso, { zone });

describe("nextOccurrence — month-end fallback", () => {
  test("31st anchor falls to 28 Feb in a non-leap year", () => {
    const next = nextOccurrence(d("2026-01-31"), "monthly", 31, zone);
    expect(next.toISODate()).toBe("2026-02-28");
  });

  test("31st anchor falls to 30 Apr", () => {
    const next = nextOccurrence(d("2026-03-31"), "monthly", 31, zone);
    expect(next.toISODate()).toBe("2026-04-30");
  });

  test("29th anchor hits 29 Feb in a leap year", () => {
    const next = nextOccurrence(d("2028-01-29"), "monthly", 29, zone);
    expect(next.toISODate()).toBe("2028-02-29");
  });

  test("1st anchor is stable", () => {
    expect(nextOccurrence(d("2026-07-01"), "monthly", 1, zone).toISODate()).toBe("2026-08-01");
  });

  test("daily and weekly advance correctly", () => {
    expect(nextOccurrence(d("2026-07-01"), "daily", 1, zone).toISODate()).toBe("2026-07-02");
    expect(nextOccurrence(d("2026-07-01"), "weekly", 1, zone).toISODate()).toBe("2026-07-08");
  });
});

describe("occurrencesBetween — catch-up", () => {
  test("generates every missed monthly occurrence in order", () => {
    const out = occurrencesBetween(d("2026-04-15"), d("2026-07-20"), "monthly", 15, zone);
    expect(out.map((o) => o.toISODate())).toEqual([
      "2026-05-15",
      "2026-06-15",
      "2026-07-15",
    ]);
  });

  test("no occurrences when already current", () => {
    expect(occurrencesBetween(d("2026-07-15"), d("2026-07-20"), "monthly", 15, zone)).toHaveLength(0);
  });
});

describe("occurrenceKey — idempotency", () => {
  test("stable per rule + due date", () => {
    expect(occurrenceKey("rule1", d("2026-08-01"))).toBe("rule1_2026-08-01");
  });
});
