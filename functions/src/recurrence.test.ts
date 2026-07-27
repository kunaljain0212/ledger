import { DateTime } from "luxon";
import {
  localIso,
  nextOccurrence,
  occurrencesBetween,
  occurrenceKey,
  plannedOccurrences,
} from "./recurrence";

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

describe("localIso — offset-less local ISO, matching the Dart client", () => {
  test("date-only value renders like Dart's toIso8601String", () => {
    expect(localIso(d("2026-07-15"))).toBe("2026-07-15T00:00:00.000");
  });
});

describe("plannedOccurrences — client planner parity", () => {
  test("fresh rule seeds from its stored nextOccurrence (no back-fill past it)", () => {
    const out = plannedOccurrences(
      { interval: "monthly", anchorDay: 10, nextOccurrence: "2026-05-10" },
      d("2026-07-20")
    );
    expect(out.map((o) => o.toISODate())).toEqual([
      "2026-05-10",
      "2026-06-10",
      "2026-07-10",
    ]);
  });

  test("generated rule continues strictly after lastGeneratedAt", () => {
    const out = plannedOccurrences(
      {
        interval: "monthly",
        anchorDay: 10,
        lastGeneratedAt: "2026-06-10",
        nextOccurrence: "2026-05-10", // stale seed must be ignored
      },
      d("2026-07-20")
    );
    expect(out.map((o) => o.toISODate())).toEqual(["2026-07-10"]);
  });

  test("respects endDate", () => {
    const out = plannedOccurrences(
      {
        interval: "monthly",
        anchorDay: 10,
        nextOccurrence: "2026-05-10",
        endDate: "2026-06-15",
      },
      d("2026-09-01")
    );
    expect(out.map((o) => o.toISODate())).toEqual(["2026-05-10", "2026-06-10"]);
  });

  test("custom intervals are always skipped", () => {
    expect(
      plannedOccurrences(
        { interval: "custom", anchorDay: 1, nextOccurrence: "2026-05-01" },
        d("2026-07-20")
      )
    ).toEqual([]);
  });

  test("weekly rules step by 7 days", () => {
    const out = plannedOccurrences(
      { interval: "weekly", anchorDay: 1, nextOccurrence: "2026-07-01" },
      d("2026-07-16")
    );
    expect(out.map((o) => o.toISODate())).toEqual([
      "2026-07-01",
      "2026-07-08",
      "2026-07-15",
    ]);
  });

  test("no watermark and no seed owes nothing", () => {
    expect(
      plannedOccurrences({ interval: "monthly", anchorDay: 1 }, d("2026-07-20"))
    ).toEqual([]);
  });
});
