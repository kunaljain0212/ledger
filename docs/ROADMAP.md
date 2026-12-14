# Ledger — Implementation Roadmap & Screen Inventory

Manual money-management app for iOS & Android. Flutter + Firebase.
Design reference: `design/Ledger.dc.html` (imported from the Claude Design project).

## Architecture (chosen)

- **State:** Riverpod. **Routing:** go_router. **Fonts:** google_fonts (DM Sans + Instrument Serif).
- **Money:** integer minor units (`lib/core/money/money.dart`), Indian digit grouping in the presentation layer only.
- **Backend:** Firebase (anonymous Auth identity + Firestore + Cloud Functions; no Cloud Storage). Firebase project **`ledger-app-5541fc`**.
- **Layers:** `core/` (theme, money, firebase) · `domain/` (enums, models) · `data/` (repository interface + in-memory adapter + providers) · `widgets/` (design system) · `features/` (screens) · `routing/`.
- **Data source today:** in-memory repository seeded with the design fixtures (`data/sample/sample_data.dart`), behind the `LedgerRepository` interface so a Firestore adapter drops in without touching feature code.

### Deviation from the design (documented)
The design copy states the app is **local-only with no cloud backup**. Per the engineering brief, we build a **Firebase-backed** product instead, so that copy is updated to reflect secure cloud sync (e.g. the lock screen now says "syncs securely to your Ledger cloud identity"). The visual language is otherwise preserved verbatim.

## Screen inventory & status

| # | Screen | Route / location | Status |
|---|--------|------------------|--------|
| 1 | App Lock | `/lock` · `features/app_lock` | ✅ UI built (biometric wiring pending, Phase 2) |
| 2 | Home dashboard | shell tab 0 · `features/home` | ✅ Built (derived net worth, income/spending, accounts, recent) |
| 3 | Accounts | shell tab 1 · `features/accounts` | ✅ Built (grouped, filters, card utilisation) |
| 4 | Statistics | shell tab 2 · `features/statistics` | ◑ Foundation (period bar, net-worth sparkline + summary, tag bars) |
| 5 | Transactions | shell tab 3 · `features/transactions` | ✅ Built (day grouping, shared filter sheet, month summary card, pagination affordance) |
| 6 | Add transaction | `/add` · `features/transactions` | ✅ Built (amount-first keypad, type segments, card note logic pending) |
| 7 | Account detail (bank) | — | ⬜ Phase 3 |
| 8 | Update balance / reconcile | — | ⬜ Phase 3 |
| 9 | Credit card detail | — | ⬜ Phase 5 |
| 10 | Statements list | — | ⬜ Phase 5 |
| 11 | Statement detail | — | ⬜ Phase 5 |
| 12 | Transaction detail | — | ⬜ Phase 4 |
| 13 | Recurring | — | ⬜ Phase 6 |
| 14 | Tags | — | ⬜ Phase 6 |
| 15 | Onboarding (add first account) | — | ⬜ Phase 2 |
| 16 | More & settings | — | ⬜ Phase 8 |
| 17 | Edge-case states reference | — | ⬜ (patterns applied inline per screen) |
| — | Bottom sheet (account/tag picker) | shared | ⬜ Phase 4 |
| — | Confirm / destructive dialog | shared | ⬜ Phase 4 |

Reusable components built: `MoneyText` (sign glyph + a11y label), `SurfaceCard`, `GlyphBadge`, `SectionHeader`, `LedgerChip`, `StatusChip`, `TransactionRow`, bottom nav.

## Phased plan

- **Phase 1 — Foundation** ✅ tokens/theme, money, domain models, repository + providers, design-system widgets, core screens (Lock, Home, Accounts, Add, Transactions, Statistics foundation), routing, Firebase config + Rules + indexes, unit + widget tests.
- **Phase 2 — Identity & local security:** Firebase Auth (recommend Sign in with Apple + Google + anonymous→link); onboarding; `local_auth` biometric; Argon2id PIN in `flutter_secure_storage`; lifecycle lock; app-switcher privacy.
- **Phase 3 — Accounts & balances:** Firestore adapter for `LedgerRepository`; account/sub-account detail + edit; reconciliation (correction vs transaction) with audit history; archival.
- **Phase 4 — Transactions & receipts:** atomic ledger writes (Firestore transactions); transfer model; transaction detail with before/after balances; edit/delete reversal; receipt upload to Storage; offline states; account/tag sheets; confirm dialogs.
- **Phase 5 — Credit cards & statements:** card detail, cycle, statements list/detail; payment allocation; scheduled statement generation Cloud Function (idempotent).
- **Phase 6 — Tags & recurring:** default-tag seeding, tag management (merge/reassign/archive); recurring rules + idempotent catch-up generation; attention states.
- **Phase 7 — Dashboard & statistics:** trusted summaries + rebuild function; full chart set; period ranges.
- **Phase 8 — Settings & data lifecycle:** preferences, export, complete data deletion (re-auth), identity linking.
- **Phase 9 — Hardening:** emulator Rules tests, a11y audit, performance, iOS/Android device verification, docs.

## Status update 2 — functional write path, security, functions, onboarding
- **Add-transaction Save persists** through the atomic `TransactionWriter` (real account/tag pickers, card-spend note, offline-safe); **transaction Delete** reverses effects once; **reconcile Save** writes a correction (audit record) or a real entry, both with editable "actual now".
- **Local security wired**: `local_auth` biometric + Argon2id PIN (`PinService`, unique salt, constant-time verify, doubling lockout) in Keychain/Keystore secure storage; `LockController` re-locks on background; PIN pad + biometric on the lock screen. iOS `NSFaceIDUsageDescription` + Android `USE_BIOMETRIC` + `FlutterFragmentActivity` added. PIN logic unit-tested (no plaintext, unique salt, lockout).
- **Onboarding screen** built (`/onboarding`) — the last missing screen. All 17 screens now exist.
- **Cloud Functions** scaffolded + type-checked (`functions/`): `generateRecurring` (idempotent, month-end fallback), `generateStatements` (one per cycle), `markOverdueStatements`, `deleteAllUserData` (re-auth, recursive). Pure recurrence logic **unit-tested (8 tests pass)**.
- **ADRs** written: 0001 identity · 0002 ledger source of truth · 0003 recurring & statements · 0004 PIN/multi-currency/offline.
- Verified on iOS simulator: Add screen loads live defaults from Firestore, Save gating correct. Flutter: analyze clean, **23 tests**. Functions: **8 tests**.

## Status update — all 16 screens built + Firebase live
- **Every screen 1–17 is built** except Onboarding (#15, Phase 2). Detail/secondary screens wired via go_router: `/account/:id`, `/balance`, `/card`, `/statements`, `/statement`, `/txn/:id`, `/recurring`, `/tags`, `/more`, `/states`. Shared `showPickerSheet` + `showLedgerConfirm` built.
- **Firebase is live** on project **`ledger-app-5541fc`**: anonymous auth, Firestore rules+indexes deployed, per-user seeding, reactive snapshot streaming, atomic `TransactionWriter`. Verified end-to-end on the iOS simulator (6 screens screenshotted rendering live Firestore data).
- Debug screenshot hooks: `--dart-define=START=<route>` (bypass lock) and `--dart-define=TAB=<0..3>` (initial tab).

## Fully data-driven — nothing hardcoded (2026-07-26)
Every screen now reads from Firestore (via the reactive `ledgerRepositoryProvider`); no screen displays hardcoded figures.
- **New collections**: `recurringRules` + `cardStatements` — models (`RecurringRule`, `CardStatement`), streamed by `FirestoreLedgerSource`, seeded (with idempotent backfill for existing users), owner-scoped rules.
- **Statistics** computes net worth, savings rate, avg daily spend, spending-by-tag (ranked, real %), income-vs-spending, largest expenses, and card utilisation from the canonical transactions — verified on device (tag breakdown reflects actual seeded sums, not design values).
- **Recurring** reads live rules; pause/resume/skip/end persist via `RecurringWriter`. Verified on device.
- **Tags** reads live tags with computed usage counts; create/archive/delete persist via `TagWriter`.
- **Credit cards** (detail, statements, statement detail) derive from the real card account, its transactions and statements; status derived from due dates.
- **Hidden-balance** preference persists to the user's Firestore `settings` doc.
- On Firebase-live launch the fixture default is cleared to `LedgerData.empty()`; the UI shows loading/empty states until the user's real data streams in. Fixtures remain only for tests/dev without Firebase.

## Cloud Storage removed (no file uploads)
Receipt/bill upload was **removed entirely** at the user's request (2026-07-26):
`firebase_storage` dependency, `storage.rules`, the Storage block in
`firebase.json`, the receipt UI in transaction detail, the `receiptIds` model
field, the "Receipt storage" settings row, and the Storage cleanup in
`deleteAllUserData` are all gone. The app uses only Auth + Firestore.

## Cloud Functions require Blaze to deploy
`firebase deploy --only functions` needs the **Blaze (pay-as-you-go)** plan
(the project is currently on Spark). The functions code + tests are ready;
deploy after upgrading at
https://console.firebase.google.com/project/ledger-app-5541fc/usage/details.
Everything else (Firestore, Auth, all app code) works on the current plan.

## Onboarding now persists
`/onboarding` (reached from Accounts "+ Add") captures type/name/first-sub/opening-balance and writes the account + first sub-account atomically via `AccountWriter` (batched). Save gated on a non-empty name.

## Client-side recurring catch-up (2026-07-27)
Recurring rules now materialise into real transactions **on the client**, on app
open, standing in for the undeployed `generateRecurring` Cloud Function while the
project stays on the Spark plan.

- **Pure math** — `lib/domain/recurrence.dart` is a faithful port of
  `functions/src/recurrence.ts` (`nextOccurrence`, `occurrencesBetween`,
  `occurrenceKey`), including the month-end fallback (29–31 → last valid day of
  shorter months) and the 1000-iteration runaway cap. A Dart test
  (`test/recurrence_test.dart`) mirrors the 8 TS tests.
- **Catch-up service** — `lib/data/recurring_catchup.dart`
  (`RecurringCatchupService` + `plannedOccurrences`) generates every occurrence
  each **enabled + automatic** rule owes between its last generation and today
  (Asia/Kolkata), in order. Skips `reviewBeforeAdding` (queued for a future
  review UI), `paused`/`ended`/`attention`, and rules whose source/destination
  sub-account is gone/archived (flagged, never crashing). Generated rows carry
  `creationSource = recurring` + `recurringRuleId`; balances apply atomically via
  the existing `TransactionWriter`. After a run the rule's `lastGeneratedAt` /
  `nextOccurrence` advance via `RecurringWriter.markGenerated`.
- **Idempotency** — each occurrence has the deterministic id
  `t_<ruleId>_<yyyy-MM-dd>`, identical to the Cloud Function's. The gateway
  checks the doc exists before writing, so re-running every launch never
  duplicates and never re-applies balance deltas.
- **Trigger** — hooked into `ledgerSyncProvider`: runs **once per app session**,
  only after the user's Firestore data has loaded (`repo.loaded`).
- **Single-device caveat** — this is a single-device path. The deterministic id
  keeps it safe if `generateRecurring` is later deployed (whichever runs first
  wins; the other skips the existing doc). It is **not** safe against two devices
  generating for the same instant concurrently — deploy the Cloud Function (needs
  Blaze) for the multi-device/offline story. The `functions/` code is unchanged
  and remains the eventual server path.

## CTA / persistence hardening pass (2026-07-27)
Every button/CTA is now wired to a real Firestore-backed flow; dead, decorative,
and dangerous CTAs were removed (personal single-user app). Analyze clean, **79
Flutter tests** pass, each flow smoke-tested on the iOS simulator.

- **Credit-card statements — generate + pay.** New `StatementWriter` (freeze a
  cycle atomically + tag its transactions; `markPaid`; `applyPayment`
  oldest-first split via `FieldValue.increment`). Pure client-side generation in
  `lib/domain/statements.dart` (`plannedStatements`, `splitPaymentOldestFirst`,
  `statementChargeDelta`) mirrors the `generateStatements` Cloud Function's id
  (`<cardId>_<periodStartISO>`) so both are idempotent; orchestrated by
  `StatementCatchupService` (+ gateway), run once per session in
  `ledgerSyncProvider`. "Mark as paid" now persists the status; "Record payment"
  (card + statement detail) opens a real payment sheet that writes an asset→card
  **transfer** and splits it across statements oldest-first.
- **Set / change passcode.** New `SetPinScreen` (`/set-passcode`, verify-current
  → new → confirm) calls the previously-unreachable `PinService.setPin`. Wired to
  the More screen's "Change passcode" row.
- **Search / filters / stats period / real paging.** Transactions search + sort
  (newest/oldest) icons live; Accounts search live; Statistics period chips drive
  a range-parameterised `statisticsProvider` (`StatsPeriod` + `Statistics.from`
  now takes `startMonth`); **real load-on-scroll paging** — `FirestoreLedgerSource`
  grows its transaction window by page (`loadMoreTransactions`, exposed via
  `ledgerSourceProvider`), the spinner only shows when `hasMoreTransactions`.
  Fixed the hardcoded "of 24" and the frozen `now = 2026-07-26` day labels.
- **Home derived.** Real date + time-based greeting; net-worth delta and cash-flow
  from `summary.cashFlow`; overdue banner derived from real overdue statements
  (hidden when none); "Coming up" from real recurring rules; quick actions pass a
  kind to Add (`AddTransactionArgs.initialKind`), Update → `/balance`.
- **Settings cleanup.** `AppSettings` + `appSettingsProvider` persist Currency,
  Date format, Start of week, Financial month starts, Appearance, Lock-after to
  `users/{uid}.settings` (same deep-merge as `hiddenBalances`); real
  active-recurring / tag counts; **removed** Delete-all-data, Export, Import,
  Cloud backup, and the dead Transactions row — no inert rows remain.
- **Recurring review queue.** `reviewQueue` surfaces the oldest pending occurrence
  of each enabled `reviewBeforeAdding` rule; Approve creates the transaction
  (`TransactionWriter`) and advances the rule, Skip advances without creating.
  Rendered as an "Awaiting review" section on the Recurring screen. (Catch-up
  still skips review-mode rules — the queue is their path.)

## Known limitations (current)
- **Functions not deployed** — blocked on the Blaze upgrade above (code + tests ready). Cloud Storage was removed entirely (no file uploads).
- Recurring generation runs **client-side** for now (see above); the Cloud
  Function equivalent is written but undeployed. Statement generation + summary
  aggregation Cloud Functions are written (`functions/`) but likewise undeployed.
- Receipts/attachments: **removed from scope** (no Cloud Storage).
- Onboarding (#15) built and persists; sample ledger is dev-seeded (`kDebugMode`) — real users build their own.
- Single light theme; dark theme deferred (token layer already supports it). The Appearance setting persists but does not yet re-theme the app.
- Settings that persist but don't yet change behaviour: Currency (display is INR-only), Date format, Start of week, Financial month starts, Lock-after (the value is stored; wiring these into formatting / analytics boundaries / lock timing is a follow-up).

## Onboarding flow (2026-10-20)
Welcome → sign in (Google / email+password, create or log in, password reset) →
currency (one tap, region-guessed, `ONBOARDING_VARIANT=A` skips it) → dashboard.
Opening balance is optional ("Add a starting balance first"). The first expense
or income can be saved before any account exists (no balance moves; net worth
shows "Not set up yet" instead of ₹0). Ledger currency is real now: stored as an
ISO code in `users/{uid}.settings.currency`, drives `Money` defaults, locked once
the ledger has accounts or transactions (no FX). Firebase Analytics funnel events
in `lib/data/analytics.dart`. Sample data now seeds only with
`--dart-define=SEED_SAMPLE=true`.
