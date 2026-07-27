# ADR-0003: Recurring & statement generation

**Status:** Accepted · 2026-07-26

## Context
Recurring transactions and credit-card statements must be generated correctly
even when the app is closed or used on multiple devices, without duplicates.

## Decision
Generation runs in **scheduled Cloud Functions** (`functions/src/index.ts`),
with client-side catch-up as a fallback only for the current user's automatic
rules. Server-side is the source of truth because it works when the app is
closed and is single-writer across devices.

- **Recurring** (`generateRecurring`, daily 01:00 Asia/Kolkata): for each
  enabled *automatic* rule, generate every missed occurrence in `(lastRun,
  today]` in order. "Review before adding" rules are queued for in-app approval,
  never auto-written. Idempotency key: `ruleId + dueDate` → transaction id
  `t_<ruleId>_<ISO date>`; a pre-write existence check guarantees at-most-once.
- **Month-end rule** (`recurrence.ts`, pure + unit-tested): a monthly/yearly
  rule anchored on day 29–31 falls back to the last valid day of shorter months
  (28/29 Feb, 30 Apr…), never rolling into the next month.
- **Statements** (`generateStatements`, daily 02:00): on a card's statement day,
  freeze the cycle into an immutable `cardStatements/<cardId>_<periodStart>` doc
  (duplicate-guarded), tag included transactions with `statementId` so later
  edits are refused, and set status `due`. `markOverdueStatements` (03:00)
  derives `overdue` from the due date; a missing due date never becomes overdue.

## Consequences
- Correct when offline/closed; retry-safe (idempotent).
- Editing a transaction inside a generated statement is blocked in-app — users
  record an adjustment on the current cycle instead (visible over silent
  history rewrite).
- Logs carry only opaque ids and counts, never amounts or titles.
