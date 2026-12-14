import { DateTime } from "luxon";
import { clampToMonth } from "./recurrence";

/**
 * Pure statement math, kept behaviourally identical to the Dart client
 * (`lib/domain/statements.dart`) so both paths converge on the same statement
 * document id and the same frozen amount, and are therefore idempotent against
 * each other.
 */

/** Whether `today` is card day-D's statement-cut day, month-end aware:
 * a statementDay of 31 cuts on the 30th in a 30-day month. */
export function isStatementCutDay(today: DateTime, statementDay: number): boolean {
  return today.day === Math.min(statementDay, today.daysInMonth ?? 28);
}

/**
 * The billing cycle a statement cut on `statementDate` freezes. Matches the
 * Dart planner exactly: periodStart = the previous month's statement day
 * (clamped to that month's last valid day), periodEnd = statementDate − 1 day.
 */
export function statementPeriod(
  statementDate: DateTime,
  statementDay: number
): { periodStart: DateTime; periodEnd: DateTime } {
  const periodEnd = statementDate.startOf("day").minus({ days: 1 });
  const periodStart = clampToMonth(
    statementDate.startOf("day").minus({ months: 1 }),
    statementDay
  );
  return { periodStart, periodEnd };
}

/** Statement doc id: `<cardId>_<isoDate(periodStart)>`, matching the client. */
export function statementId(cardAccountId: string, periodStart: DateTime): string {
  return `${cardAccountId}_${periodStart.toISODate()}`;
}

/** The transaction fields the charge math reads. */
export interface TxnLike {
  kind: string;
  amountMinor: number;
  tagId?: string | null;
  source?: { accountId?: string } | null;
  destination?: { accountId?: string } | null;
}

export function isCashbackTag(name: unknown): boolean {
  return typeof name === "string" && name.trim().toLowerCase() === "cashback";
}

/**
 * How much a transaction adds to a card's frozen statement balance — a
 * faithful port of the Dart `statementChargeDelta`:
 * - expense sourced from the card → +amount (a purchase);
 * - refund or cashback to the card → −amount;
 * - transfers (bill payments), other income, adjustments → 0. Payments are tracked
 *   via `paidMinor`, never counted into the frozen amount.
 */
export function statementChargeDelta(t: TxnLike, cardAccountId: string, cashbackTagIds?: ReadonlySet<string>): number {
  const srcOnCard = t.source?.accountId === cardAccountId;
  const dstOnCard = t.destination?.accountId === cardAccountId;
  switch (t.kind) {
    case "expense":
      return srcOnCard ? t.amountMinor : 0;
    case "refund":
      return dstOnCard ? -t.amountMinor : 0;
    case "income":
      return dstOnCard && t.tagId && cashbackTagIds?.has(t.tagId) ? -t.amountMinor : 0;
    default:
      return 0;
  }
}

/** A signed minor-unit balance change for one sub-account. */
export interface BalanceDelta {
  accountId: string;
  subAccountId: string;
  deltaMinor: number;
}

/** The transaction fields the balance math reads. */
export interface BalanceTxnLike {
  kind: string;
  amountMinor: number;
  source?: { accountId?: string; subAccountId?: string } | null;
  destination?: { accountId?: string; subAccountId?: string } | null;
}

/**
 * Per-sub-account balance deltas for a transaction — a faithful port of the
 * Dart `TransactionWriter.balanceDeltas` sign convention:
 * - expense: source −amount
 * - income: destination +amount
 * - transfer: source −amount, destination +amount
 * - refund / adjustment: destination +amount
 */
export function balanceDeltas(t: BalanceTxnLike): BalanceDelta[] {
  const out: BalanceDelta[] = [];
  const src = t.source;
  const dst = t.destination;
  const push = (
    ref: { accountId?: string; subAccountId?: string } | null | undefined,
    delta: number
  ) => {
    if (ref?.accountId && ref?.subAccountId) {
      out.push({ accountId: ref.accountId, subAccountId: ref.subAccountId, deltaMinor: delta });
    }
  };
  switch (t.kind) {
    case "expense":
      push(src, -t.amountMinor);
      break;
    case "income":
      push(dst, t.amountMinor);
      break;
    case "transfer":
      push(src, -t.amountMinor);
      push(dst, t.amountMinor);
      break;
    case "refund":
    case "adjustment":
      push(dst, t.amountMinor);
      break;
  }
  return out;
}
