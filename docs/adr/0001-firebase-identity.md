# ADR-0001: Firebase identity strategy

**Status:** Accepted · 2026-07-26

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
