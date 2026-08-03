# Plan: productize catch-up banner, commit session work, build in-place split editing

Branch: `feat/recurring-split-expenses`. Flutter app. Build/verify commands:
- `flutter analyze`
- `flutter test <path>` (relevant suites called out per task)
- Dev IPA (device install): `flutter build ipa --release --export-options-plist <dev-export-plist>` where the plist uses `method: development`, `teamID: 2UXJW2BD56`, `signingStyle: automatic`. App Store export fails (no distribution cert) — use development.

There is **uncommitted work in the tree** from a prior debugging session (list in Task 3). Tasks 1 and 2 build on top of it; do not revert it.

---

## Task 1 — Productize (don't fully delete) the recurring catch-up failure banner

### Background
`lib/features/recurring/recurring_screen.dart` currently renders `_CatchupDiagBanner`, a debug-style banner. It reads `ref.watch(lastCatchupReportProvider)?.diagnostics`, filtered in `build` to rows whose `status` starts with `error`/`blocked`. Each row shows the rule title, a raw status string (including raw exception text like `error — Bad state: …`), and the opaque rule id.

The banner exists because a recurring rule that fails to generate is otherwise **silent** (see `SkipReason.error`/`blockedAccount` in `lib/data/recurring_catchup.dart` — surfaced in no other UI). That safety net is worth keeping; the raw-exception / rule-id presentation is not.

### Goal
Keep a **user-facing** "a schedule couldn't generate" banner; drop the debug character.

### Changes
1. In `_CatchupDiagBanner` (`recurring_screen.dart`):
   - Remove the raw rule-id line and the `bug_report_outlined` icon (use `error_outline`, matching `_AttentionBanner`).
   - Replace the raw `status` string with human copy mapped from the skip reason:
     - `blockedAccount` → "account unavailable — check the linked account"
     - `error` → "couldn't generate — will retry on next open"
   - Header: "Couldn't generate · N".
2. Map reasons cleanly instead of `status.startsWith(...)` string-sniffing. Add to `CatchupReport` (in `lib/data/recurring_catchup.dart`) a typed accessor, e.g.
   ```dart
   List<({String ruleId, SkipReason reason})> get problems => [
     for (final r in results)
       if (r.skipped == SkipReason.error || r.skipped == SkipReason.blockedAccount)
         (ruleId: r.ruleId, reason: r.skipped!),
   ];
   ```
   Have the screen watch `problems` and render friendly copy. Keep the existing `diagnostics`/`errors` getters if still referenced, else remove.
3. Keep the raw exception in logs only — the `debugPrint('[Ledger] recurring rule … failed: …')` in `_runRule`'s `catch` (already present) stays; nothing raw in the release UI.

### Verify
`flutter analyze`; open Recurring with no failures → no banner; with a forced failure → friendly banner, no raw text.

---

## Task 2 — True in-place editing of a shared expense (amount + split)

### Background / current gaps
- There is **no edit flow** for a shared expense today. `add_shared_expense_screen.dart` only **creates** (`SharedWriter.createSharedExpense`); the Friends expense sheet (`friend_detail_screen.dart:_openExpenseSheet`) offers only **cancel** (creator) and **dispute** (participant).
- Editing a generated/manual shared expense's `t_se_…` ledger entry through the plain expense flow was corrupting it; that path is now **locked** in `transaction_detail_screen.dart` (`sharedExpenseId != null` ⇒ Edit/Delete hidden, note points to Friends). This task adds the real edit flow that the note refers to.

### Data model (already in code)
- `SharedExpense` (`lib/domain/shared/shared_models.dart`): `id, connectionId, memberUids, creatorId, title, currency, totalMinor, date, splitMethod, shares: List<ParticipantShare>, state, payerAccountLabel, tagId`. `payerShareMinor()` = creator's share. `isActive` = `state == confirmed`.
- The payer's ledger entry id is deterministic: `t_se_<expenseId>` (`shared_writer.dart` / `domain/recurrence.dart:sharedOccurrenceTxnId`). It carries `amountMinor=totalMinor`, `source=payerAccount`, `sharedExpenseId`, `personalShareMinor=payerShare`, and now `recurringRuleId` (optional).
- Firestore rules (`firestore.rules`): `sharedExpenses` `allow update: if isMember()` — update is permitted; keep `creatorId`/`memberUids` unchanged in the write.

### Design
Reuse `AddSharedExpenseScreen` in an **edit mode**, and add one atomic writer method. Editing is **creator-only, pre-cancellation**. In R2 there's no per-expense settlement allocation, so editing amount/shares just changes the connection's net balance — acceptable. Do **not** allow editing a `cancelled` expense.

#### 2a. Writer: `SharedWriter.updateSharedExpense`
Add to `lib/data/firestore/shared_writer.dart`:
```dart
/// Edits an existing shared expense in place (creator-only, pre-cancellation).
/// Rewrites the SE doc's editable fields and re-diffs the payer's `t_se_<id>`
/// ledger entry so the account balance moves by exactly the delta. Atomic.
Future<SharedExpense> updateSharedExpense({
  required SharedExpense existing,
  required String title,
  required int totalMinor,
  required DateTime date,
  required SplitMethod method,
  required List<ParticipantShare> shares,
  required AccountRef payerAccount,
  String? tagId,
}) async { ... }
```
Implementation notes:
- Guard: `existing.creatorId == me.uid` (else throw StateError); `existing.isActive` (don't edit cancelled).
- Build the updated `SharedExpense` (preserve `id, connectionId, memberUids, creatorId, state, currency, createdAt`; replace `title, totalMinor, date, splitMethod, shares, payerAccountLabel, tagId`).
- Update `refs.sharedExpenses.doc(existing.id)` with the new map (`SetOptions(merge:true)` or a field update — do **not** drop `createdAt`).
- Re-diff the ledger entry `t_se_<existing.id>` via **`TransactionWriter.update(previous, updated)`** (same pattern as `add_transaction`), where:
  - `previous` = the current `t_se_` ledger txn (fetch it, or reconstruct from `existing`: amount `existing.totalMinor`, source = the account matching `existing.payerAccountLabel`… — safer to **read the stored `t_se_` doc** and `LedgerTransaction.fromMap` it, mirroring `TransactionWriter.delete`, so the reversal matches what was actually applied).
  - `updated` = new `t_se_` txn: `amountMinor=totalMinor`, `source=payerAccount`, `title`, `tagId`, `date`, `sharedExpenseId=existing.id`, `personalShareMinor=<new payer share>`, `recurringRuleId` preserved from the previous entry, `creationSource` preserved.
- Prefer doing the SE-doc write and the ledger re-diff so both land; `TransactionWriter.update` already runs its balance change in a Firestore transaction. If you want strict all-or-nothing across both docs, fold both into a single `runTransaction` (follow `TransactionWriter.update`'s structure). At minimum: write the SE doc, then `TransactionWriter.update`; on failure surface an error and don't leave a half-edit (the ledger re-diff is the balance-affecting part — do it last so a SE-doc failure aborts before touching balances).

#### 2b. Screen: edit mode in `AddSharedExpenseScreen`
`lib/features/friends/add_shared_expense_screen.dart`:
- Extend `SharedExpensePrefill` with `final SharedExpense? editing;` (keep `replaces` for convert-to-split; the two are mutually exclusive).
- In `initState`, when `editing != null`, hydrate: `_amount` from `totalMinor`, `_method`, `_date`, `_title`, and per-participant weights/exacts + `_payerIncluded` from `editing.shares` (identify "me" via `me.uid`, matching `edit_recurring_screen._hydrateShared`). Hydrate once (guard flag), since `me` comes from a provider.
- **`_account` (Pay from):** prefill from the payer's ledger entry, **not** from the SE doc. The `sharedExpenses` doc stores only `payerAccountLabel` (a display string, no ids — see the `payerAccountLabel` comment in `shared_models.dart`), so it can't rebuild an `AccountRef`. The `t_se_<editing.id>` ledger entry **does** carry the real `source` `AccountRef` (with `subAccountId`). Read that txn (via `repo.transactions` if it's in the window, else fetch `refs.transactions.doc('t_se_${editing.id}')`) and set `_account = txn.source`. The writer already reads the same `t_se_` doc to re-diff the balance, so it's in hand anyway. Only if that read fails should you fall back to leaving `_account` null (validator then forces a re-pick).
- Header title: "Edit split" when editing; Save button label unchanged.
- In `_save`: if `widget.prefill?.editing != null`, call `updateSharedExpense(existing: editing, …)` instead of `createSharedExpense(…)`; skip the `replaces` delete branch (edit has no `replaces`). Then `ref.invalidate(sharedLedgerProvider)` and `context.pop()`.

#### 2c. Wiring: entry point from Friends
`lib/features/friends/friend_detail_screen.dart` `_openExpenseSheet`, inside `if (iCreated)` and only when `e.isActive`:
- Add an "Edit expense" button above "Cancel this expense":
  ```dart
  _sheetBtn('Edit expense', AppColors.green, () {
    Navigator.pop(ctx);
    context.push('/friends/${e.connectionId}/add-expense',
        extra: SharedExpensePrefill(editing: e));
  });
  ```
- Route already exists (`/friends/:connId/add-expense` → `AddSharedExpenseScreen`, see `app_router.dart`). Confirm it forwards `extra` as `SharedExpensePrefill`.

#### 2d. (Optional, nice) deep-link from transaction detail
In `transaction_detail_screen.dart`, the shared-lock note could become a tappable "Edit in Friends" that routes to `/friends/<connId>/add-expense` with the resolved `SharedExpense`. Requires loading the `SharedExpense` by `txn.sharedExpenseId` (fetch the doc, or via `sharedLedgerProvider`). Skip if it adds much; the Friends entry point (2c) is sufficient.

### Edge cases / constraints
- **Creator-only**: participant (non-creator) must not see "Edit"; the sheet already branches on `iCreated`.
- **Cancelled**: never editable (`isActive` guard both in UI and writer).
- **Disputed share**: allow edit; after amount/shares change, the friend's dispute state on their share may be stale — simplest R2 behavior: preserve existing `ShareState` per uid where the uid still exists, default new/absent to `confirmed`. Document this in a comment.
- **Payer account resolution**: prefill `_account` from the `t_se_<id>` ledger entry's `source` `AccountRef` (has the real `subAccountId`), not from the SE doc's label-only `payerAccountLabel`. Fall back to null (force re-pick) only if the ledger entry can't be read.
- **"I'm not part of this"** toggle: preserve on hydrate (`_payerIncluded = editing.shares.any((s) => s.uid == me.uid)`).
- **Analytics**: `personalShareMinor` on the `t_se_` entry must be updated to the new payer share, else spend analytics drift.

### Tests (add to `test/shared_expenses_flow_test.dart` or a new file)
- `updateSharedExpense` changes `totalMinor` and re-diffs the payer balance by exactly the delta (e.g. 29000 → 26000 moves balance +3000 net), and updates `personalShareMinor`.
- Editing shares (equal → ratio, or new exact amounts) updates the stored `shares` and the payer's `personalShareMinor`.
- Non-creator or cancelled expense → writer throws / no-op.
- Hydration round-trip: build a `SharedExpense`, hydrate the screen state helper, produce participants that re-`computeShares` to the same shares (unit-test the pure hydrate/participant logic if extracted; otherwise a widget test à la `recurring_split_ui_test.dart`).

### Verify
`flutter analyze`; `flutter test test/shared_expenses_flow_test.dart test/recurring_split_ui_test.dart`; on device: Friends → expense → **Edit expense** → change 29000 to 26000 → Save → balance moves by 3000, your-share updates, friend's net recomputes; cancelled expenses show no Edit.

---

## Task 3 — Commit the session's work

Uncommitted files in the tree (prior session — recurring shared-rule race fix, resume re-run, catch-up failure surfacing, balance-correction visibility, within-day createdAt sort, shared-expense edit/delete lock):
```
lib/app.dart
lib/data/firestore/firebase_providers.dart
lib/data/firestore/firestore_ledger_source.dart
lib/data/firestore/recurring_catchup_gateway.dart
lib/data/firestore/shared_providers.dart
lib/data/firestore/shared_writer.dart
lib/data/ledger_repository.dart
lib/data/providers.dart
lib/data/recurring_catchup.dart
lib/domain/models/ledger_transaction.dart
lib/features/recurring/recurring_screen.dart
lib/features/transactions/add_transaction_screen.dart
lib/features/transactions/transaction_detail_screen.dart
test/ledger_logic_test.dart
```
Plus Task 1 and Task 2 changes.

Suggested split into focused commits (all on `feat/recurring-split-expenses`):
1. `fix(recurring): resolve shared-rule catch-up race + surface generation failures`
   - `shared_providers.dart` (authState fallback), `app.dart` (resume re-run), `firebase_providers.dart` (`catchupRunnerProvider`, store report), `recurring_catchup.dart` (error text + log + `problems`/`diagnostics`), `providers.dart` (`lastCatchupReportProvider`), `recurring_screen.dart` (banner), plus Task 1 productization.
2. `feat(ledger): surface balance corrections in activity + creation-time ordering`
   - `firestore_ledger_source.dart` (stream `balanceAdjustments`), `ledger_repository.dart` (`_byDayThenCreated`), `ledger_transaction.dart` (`createdAt` parse), `test/ledger_logic_test.dart`.
3. `fix(shared): lock shared-expense edit/delete in the plain flow; link recurring occurrences`
   - `transaction_detail_screen.dart`, `add_transaction_screen.dart` (preserve shared fields), `shared_writer.dart` + `recurring_catchup_gateway.dart` (`recurringRuleId` on `t_se_`).
4. `feat(shared): in-place editing of a split's amount and shares` (Task 2).

Commit-message footer required by repo convention:
```
Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>
```
Do not push unless asked. Run `flutter analyze` + full `flutter test` before committing.
