# ADR-0002: Ledger source of truth & balance strategy

**Status:** Accepted · 2026-07-26

## Context
Balances can be canonical, or the transaction ledger can be canonical with
cached balances, or a hybrid. We need atomic transfers, an audit trail, manual
corrections, offline support, and analytics that never double-count.

## Decision
**Hybrid ledger with denormalised, rebuildable cached balances.**
- The transaction ledger + balance-adjustment audit records are canonical.
- Each sub-account carries a cached `currentBalanceMinor`.
- Every write applies its balance effect **atomically** with the ledger row in a
  single Firestore transaction (`TransactionWriter`). A transaction never exists
  with only some effects applied.
- Cached balances are **rebuildable** from the canonical records (repair job).

## Invariants (enforced in code + tested)
- A transfer has exactly one source and one destination; they must differ.
- A transaction affects balances at most once. Editing reverses the old effect
  before applying the new; deleting reverses exactly once.
- Money is integer **minor units** — never binary floating point.
- Transfers and balance corrections are excluded from spending analytics.
- Card purchases count as expenses on the purchase date; card payments are
  transfers and are not counted again.
- A recurring occurrence is generated at most once (idempotency key
  `ruleId + dueDate`). A card statement exists at most once per cycle.

## Consequences
- Fast reads (cached balances) without full-history recalculation on launch.
- Balance-effect logic is a pure function (`TransactionWriter.balanceDeltas`),
  unit-tested independently of Firestore.
- A summaries/repair Cloud Function can rebuild caches if they ever drift.
