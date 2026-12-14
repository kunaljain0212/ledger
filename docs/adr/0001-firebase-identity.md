# ADR-0001: Firebase identity strategy

**Status:** Accepted · 2026-07-26 · Amended 2026-10-20 (see below)

## Context
Cloud data must be owned by a Firebase identity, but the design only shows a
local PIN/biometric lock. We need the smallest design-consistent identity flow
that gives secure ownership.

## Decision
Start with **anonymous authentication** (`AuthService.ensureSignedIn` on launch)
so a user gets a real owning `uid` immediately, then support **linking** to a
permanent provider (Sign in with Apple, Google, email) later
(`AuthService.linkWithCredential`).

The local biometric/PIN lock (`local_auth` + Argon2id PIN) is a **separate
layer** — it answers "may this device holder open the app", not "who owns the
cloud data". Neither is ever treated as a Firebase credential.

## Consequences
- Zero-friction first run; data has a real owner from the first write.
- **Recovery limitation:** an unlinked anonymous account cannot be recovered
  after reinstall or device loss. This must be stated plainly in Settings and at
  the point of linking — biometric/PIN alone never restores cloud ownership.
- Linking preserves the anonymous uid's data. Accidental anonymous replacement
  (e.g. signing into a different account) is guarded by prompting before any
  destructive identity change.
- Multi-device requires linking first.

## Alternatives considered
Email/password or passwordless-only (adds friction before any value); Google/
Apple-only (forces an account choice up front, less design-consistent).

## Amendment (2026-10-20): sign in during onboarding

Anonymous-first is retired for new installs. The launch flow is now
welcome → sign in (Google, or email+password) → currency → dashboard, gated by
`onboardingStageProvider` + a go_router redirect (`features/onboarding/`).
Reasons: recovery after reinstall is the main thing users need from an account,
and an unlinked anonymous ledger silently can't offer it.

- `ensureSignedIn` is gone; launch never mints an identity. Sign-out is a plain
  `signOut()` back to the welcome screen (no fresh anonymous ledger).
- Existing anonymous installs keep working unchanged and are not gated; they can
  still link a provider from Account (same uid, data preserved).
- Onboarding state lives on `users/{uid}`: `onboardingComplete` (set by setup)
  plus `schemaVersion` 2 for users seeded after this change. Users seeded
  earlier (version 1) count as onboarded, so returning users never repeat setup.
- On any uid change the client clears in-memory ledger, settings and search
  state (`resetSessionState`) so account switching can't show another user's data.
