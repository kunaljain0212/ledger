import { DateTime } from "luxon";
import {
  balanceDeltas,
  isStatementCutDay,
  statementChargeDelta,
  statementId,
  statementPeriod,
} from "./statements";

const zone = "Asia/Kolkata";
const d = (iso: string) => DateTime.fromISO(iso, { zone });

describe("isStatementCutDay — month-end aware", () => {
  test("plain day matches", () => {
    expect(isStatementCutDay(d("2026-07-15"), 15)).toBe(true);
    expect(isStatementCutDay(d("2026-07-14"), 15)).toBe(false);
  });

  test("day 31 cuts on the 30th of a 30-day month", () => {
    expect(isStatementCutDay(d("2026-06-30"), 31)).toBe(true);
    expect(isStatementCutDay(d("2026-06-29"), 31)).toBe(false);
  });

  test("day 31 cuts on 28 Feb in a non-leap year", () => {
    expect(isStatementCutDay(d("2026-02-28"), 31)).toBe(true);
  });
});

describe("statementPeriod + statementId — match the Dart client", () => {
  test("mid-month cycle: periodStart = prev month's statement day", () => {
    const { periodStart, periodEnd } = statementPeriod(d("2026-07-15"), 15);
    expect(periodStart.toISODate()).toBe("2026-06-15");
    expect(periodEnd.toISODate()).toBe("2026-07-14");
    expect(statementId("card1", periodStart)).toBe("card1_2026-06-15");
  });

  test("day-31 card cutting on 1 Mar: periodStart clamps to 31 Jan", () => {
    // Dart: periodStart = clampDayToMonth(prev month, 31).
    const { periodStart, periodEnd } = statementPeriod(d("2026-03-31"), 31);
    expect(periodStart.toISODate()).toBe("2026-02-28");
    expect(periodEnd.toISODate()).toBe("2026-03-30");
  });

  test("cycle across a year boundary", () => {
    const { periodStart, periodEnd } = statementPeriod(d("2026-01-05"), 5);
    expect(periodStart.toISODate()).toBe("2025-12-05");
    expect(periodEnd.toISODate()).toBe("2026-01-04");
    expect(statementId("c", periodStart)).toBe("c_2025-12-05");
  });
});

describe("statementChargeDelta — matches lib/domain/statements.dart", () => {
  const card = "card1";
  const src = { accountId: card };
  const other = { accountId: "bank1" };

  test("card-sourced expense is a positive charge", () => {
    expect(
      statementChargeDelta({ kind: "expense", amountMinor: 500, source: src }, card)
    ).toBe(500);
  });

  test("refund to the card reduces the statement", () => {
    expect(
      statementChargeDelta({ kind: "refund", amountMinor: 200, destination: src }, card)
    ).toBe(-200);
  });

  test("bill payments (transfers into the card) are NOT charges", () => {
    expect(
      statementChargeDelta(
        { kind: "transfer", amountMinor: 900, source: other, destination: src },
        card
      )
    ).toBe(0);
  });

  test("income and adjustments never count; off-card rows never count", () => {
    expect(
      statementChargeDelta({ kind: "income", amountMinor: 100, destination: src }, card)
    ).toBe(0);
    expect(
      statementChargeDelta({ kind: "adjustment", amountMinor: 100, destination: src }, card)
    ).toBe(0);
    expect(
      statementChargeDelta({ kind: "expense", amountMinor: 100, source: other }, card)
    ).toBe(0);
  });
});

describe("balanceDeltas — matches the Dart TransactionWriter", () => {
  const a = { accountId: "acc1", subAccountId: "sub1" };
  const b = { accountId: "acc2", subAccountId: "sub2" };

  test("expense debits the source", () => {
    expect(balanceDeltas({ kind: "expense", amountMinor: 100, source: a })).toEqual([
      { accountId: "acc1", subAccountId: "sub1", deltaMinor: -100 },
    ]);
  });

  test("income credits the destination", () => {
    expect(balanceDeltas({ kind: "income", amountMinor: 100, destination: b })).toEqual([
      { accountId: "acc2", subAccountId: "sub2", deltaMinor: 100 },
    ]);
  });

  test("transfer moves money between both", () => {
    expect(
      balanceDeltas({ kind: "transfer", amountMinor: 100, source: a, destination: b })
    ).toEqual([
      { accountId: "acc1", subAccountId: "sub1", deltaMinor: -100 },
      { accountId: "acc2", subAccountId: "sub2", deltaMinor: 100 },
    ]);
  });

  test("refund and adjustment credit the destination", () => {
    expect(balanceDeltas({ kind: "refund", amountMinor: 50, destination: b })).toEqual([
      { accountId: "acc2", subAccountId: "sub2", deltaMinor: 50 },
    ]);
    expect(balanceDeltas({ kind: "adjustment", amountMinor: 50, destination: b })).toEqual([
      { accountId: "acc2", subAccountId: "sub2", deltaMinor: 50 },
    ]);
  });

  test("missing refs produce no deltas", () => {
    expect(balanceDeltas({ kind: "expense", amountMinor: 100 })).toEqual([]);
  });
});
