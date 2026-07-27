# ADR-0004: PIN security, multi-currency & offline

**Status:** Accepted · 2026-07-26

Three smaller decisions grouped for brevity.

## PIN security (`features/app_lock/pin_service.dart`)
The raw PIN is never persisted. We store only a **verifier**: Argon2id
(memory 19 MiB, 2 iterations, parallelism 1, 32-byte hash) over the PIN with a
unique random 16-byte salt, versioned (`v:1`) for future parameter migration,
in platform secure storage (iOS Keychain `first_unlock_this_device` / Android
Keystore-backed EncryptedSharedPreferences). Verification is constant-time.
Repeated failures trigger a temporary lockout that doubles each round
(30s, 60s, 120s…). Biometric enrolment/validation belong to the OS; the app
never receives or stores biometric data. Unit-tested: no plaintext, unique
salt, lockout engagement.

## Multi-currency (`core/money/money.dart`)
No FX system exists in v1, so totals across differing currencies are **never
combined** — `MoneyBucket` sums per-currency and the UI shows separate totals.
`Money` arithmetic asserts same-currency operands. Adding conversion later means
adding a rate source and an explicit, user-visible converted total.

## Offline & conflicts
Every write is offline-first by definition — there is no network path the user
sees; Firestore's local persistence queues writes and reflects them optimistically.
"Offline" is only ever about storage availability. Conflict policy:
**last-write-wins on server timestamp** for cached fields, while the user's
chosen effective date is preserved on the ledger row (audit metadata uses server
timestamps). Canonical records + the balance-adjustment audit trail mean caches
are always rebuildable, so a lost race never corrupts history.
