# Plan — End-to-end encryption for Ledger

Status: Draft for decision
Context: the app was built single-user (the author). Opening it to other people
means the author must stop being able to read their data. Today he can: every
field is plaintext in Firestore.

---

## 1. What E2EE buys, and what it does not

**The goal, stated precisely.** The operator of the Firebase project (the author)
must not be able to read user financial content, even with full console access,
even with a Firestore export, even under legal compulsion. Not "should not" —
*cannot*, because he does not hold the key.

**What it does not buy.** Be honest with users about all four of these:

1. **Metadata stays visible.** Document counts, creation and update timestamps,
   ciphertext sizes, how many accounts a user has, how often they open the app,
   their email address (needed for auth and for friend invitations). "How many
   transactions did this person record in March" is answerable from the server.
   Only the *content* is opaque.
2. **The author ships the binary.** E2EE means the server can't read the data.
   It does not mean the *client* can't be malicious — the author writes the code
   that holds the key. A user who distrusts him has only the sideloaded IPA to
   inspect. Mitigations, in increasing cost: publish the client source; make
   builds reproducible; eventually key transparency. State this plainly rather
   than implying the crypto solves it.
3. **Lose the key, lose the data.** There is no password reset. This is the real
   cost and it must be surfaced in the UI, not buried.
4. **Endpoints are still endpoints.** A compromised or unlocked phone reads
   everything. That's what the existing PIN and biometric lock are for.

**Threat model in one line.** Adversary = the honest-but-curious operator, plus
anyone who obtains a database dump. Not defended against: a malicious client
build, a compromised device, or a user who hands over their recovery code.

---

## 2. How this works — the concepts

### Envelope encryption / key hierarchy

The naive design — "one key, encrypt everything" — fails on three practical
grounds: changing the password would require re-encrypting the entire ledger,
a second device could never be admitted, and there'd be no way to recover.
Every real system therefore uses a **key hierarchy**.

```
  recovery code ──Argon2id──> KEK_recovery ─┐
  passphrase ────Argon2id──> KEK_pass ──────┼──unwrap──> MASTER KEY (random 256-bit)
  device keystore key ──────────────────────┘                  │
  (Secure Enclave / Android Keystore)                          │ unwraps
                                                               ▼
                                                    per-record DATA KEY
                                                               │ encrypts
                                                               ▼
                                                     the transaction row
```

Read it bottom-up:

- **Data keys** encrypt actual content. One per record (or per key-generation).
- The **master key** encrypts the data keys. It is 256 bits of CSPRNG output
  generated on-device at signup. It never leaves the device unencrypted.
- The master key is stored on the server **wrapped** — encrypted — once per
  unlocking secret. Three wraps: the device keystore (everyday use), an
  Argon2id-derived key from the user's passphrase (new device), and one from a
  recovery code (last resort).

The server holds `{wrapped_by_pass, wrapped_by_recovery}` and a pile of
ciphertext. Without a secret it never sees, that is noise.

**Why a random master key instead of deriving the key from the passphrase
directly?** Three reasons, all operational:
- Password change re-wraps one 32-byte key instead of re-encrypting every row.
- Each device can hold its own wrap, revocable independently.
- A recovery path can be added later without touching stored data.

### Per-user, never global

The key is per-user, generated per-user, and the author holds none of them. A
global key would mean the author holds it — that is server-side encryption, not
E2EE, and Firestore already does that transparently. It defends against a stolen
disk and against nothing else.

### Authenticated encryption and AAD

Use AES-256-GCM (or XChaCha20-Poly1305) — an AEAD, which both encrypts and
authenticates. Bind each ciphertext to its location with **Associated Data**:
`AAD = uid || collection || docId || schemaVersion`. Without this the operator
could move a ciphertext blob from one document to another — unable to read it,
but able to corrupt the ledger by swapping rows. With AAD, decryption of a moved
blob fails loudly.

**Nonces.** 96-bit random per encryption, stored alongside the ciphertext.
Reusing a nonce under the same key is catastrophic for GCM. This is the single
most common way hand-rolled implementations fail, and the reason for the next
rule.

### This is what production systems actually do

Verified against primary sources (three of them; a wider research sweep was cut
short by an API spend limit, so the WhatsApp point below is from the vendor
whitepaper's summary rather than a full read):

- **Bitwarden** — master password → PBKDF2 (**600,000 iterations**, salted with
  the user's email) → stretched via HKDF → unwraps a **Protected Symmetric Key**.
  Every vault item gets "a unique, random, 64-byte Cipher Key" encrypted under
  that symmetric key. An RSA keypair is generated per user at signup purely to
  make organization sharing possible later. That is precisely the §3.1 shape
  proposed here, including the unused-at-first keypair.
- **Standard Notes (protocol 004)** — Argon2id at **64 MiB memory, 5 iterations,
  parallelism 1, 128-bit salt, 512-bit output**, split into a `masterKey` and a
  `serverPassword`. Content is sealed with **XChaCha20-Poly1305** (192-bit
  nonce), and the authenticated data is `{ u: item.uuid, v: '004' }` — an AAD
  binding the ciphertext to its item identity, exactly the construction described
  above. Between the root key and items sit **items keys**, so rotating the root
  key re-encrypts only the items keys, not the notes.
- **WhatsApp encrypted backups** — the backup is encrypted client-side with a
  locally generated key; the user either memorises a **64-digit key** (never sent
  anywhere) or sets a password whose key lives in an **HSM-backed Key Vault** that
  destroys the key after a bounded number of failed attempts. Google and Apple
  hold the backup file and cannot read it.

The convergence is the point: random per-record key → wrapped by a per-user key →
wrapped by a KDF-derived secret. Three independent teams, one shape.

### Use a vetted library

`cryptography ^2.7.0` is already in `pubspec.yaml` (used for the PIN's Argon2id).
It provides AES-GCM and Argon2id. Do not hand-roll a mode of operation, a
padding scheme, or a KDF. This is the one place where the project's usual
"laziest thing that works" instinct must not apply.

---

## 3. Concrete design for Ledger

### 3.1 Key material

| Key | Size | Lives | Never |
|---|---|---|---|
| Master key | 32 B random | device keystore, in memory while unlocked | leaves device unwrapped |
| Data key | 32 B random per record | wrapped, inline in the record | stored bare |
| Identity keypair (X25519) | — | public in Firestore; private wrapped by master | private key ever plaintext server-side |

The identity keypair is not used in v1. It exists so sharing (§10) is possible
later without a key migration.

### 3.2 What NOT to reuse: the PIN

`PinService` (Argon2id, 19456 KiB / 2 iterations, salted, in Keychain) is sitting
right there and looks reusable. **It must not derive the encryption key.**

A 4–6 digit PIN is at most ~20 bits of entropy. Against an attacker who holds
the ciphertext — precisely the adversary being designed against — that is
exhaustible regardless of Argon2 parameters. The PIN's current job is fine: it
gates the UI on a device where the keystore already holds the real key, and the
lockout counter caps guesses. It is a UI gate, not a cryptographic one.

The **passphrase** for new-device enrolment is a different secret with a
different requirement: high entropy, enforced at entry (long passphrase, or a
generated recovery code — see §9).

### 3.3 Document shape

One ciphertext blob per document, not per field. Fewer nonces to manage, one
place to get it right.

```jsonc
// users/{uid}/transactions/{txnId}
{
  "v": 1,                        // envelope version
  "schemaVersion": 7,            // plaintext: drives client-side migration (§8)
  "wrappedDataKey": "<base64>",  // data key, sealed by the master key
  "nonce": "<base64, 12B>",
  "ct": "<base64>",              // AES-256-GCM over the JSON payload
  "updatedAt": <serverTimestamp>,// plaintext: sync cursor
  "deleted": false               // plaintext: tombstone, so sync can prune
}
```

Everything else — `kind`, `title`, `amountMinor`, `currency`, `date`,
`description`, `source`, `destination`, `tagId`, `personalShareMinor`,
`statementId`, `recurringRuleId`, `creationSource` — moves inside `ct`.

**Plaintext envelope, and why each field earns its place:**

| Field | Why it must stay readable |
|---|---|
| `docId` | addressing |
| `updatedAt` | delta sync cursor — the only server-side query left |
| `deleted` | tombstone pruning without decryption |
| `schemaVersion` | lets a client know it must migrate before reading (§8) |
| `v` | envelope/crypto version, for algorithm rotation |

Note `date`, `amountMinor` and `tagId` are **not** in that list. They currently
drive `orderBy` and range queries; under this design they become unqueryable
server-side. That is deliberate — see §5 for what replaces them, and §11 for the
metadata that leaks if any of them were kept plaintext for convenience.

**Deterministic document IDs leak.** `t_<ruleId>_<yyyy-MM-dd>`,
`t_se_<expenseId>`, `t_settle_<settlementId>_<uid>` are all readable. They expose
recurrence linkage, dates, and shared-expense participation. Options: (a) accept
it as declared metadata leak, (b) replace the ID with
`HMAC(masterKey, "t_<ruleId>_<date>")` truncated — keeps determinism and
idempotency, reveals nothing. **(b) is cheap; take it.** The idempotency
guarantee is preserved because the HMAC is deterministic per user.

### 3.4 Encryption boundary in code

There is exactly one good place for this. `firestore_ledger_source.dart` and the
writers (`transaction_writer.dart`, `account_writer.dart`, `recurring_writer.dart`,
`tag_writer.dart`, `statement_writer.dart`, `shared_writer.dart`) all go through
model `toMap()` / `fromMap()`. Insert an `EnvelopeCodec` there:

```dart
Map<String, dynamic> seal(String path, Map<String, dynamic> plain);
Map<String, dynamic> open(String path, Map<String, dynamic> envelope);
```

Feature code, domain models, and money math never learn that encryption exists.
That is the property that keeps this maintainable.

**Caveat — `TransactionWriter` uses `runTransaction`** and reads sub-account
balances to compute new ones. Those reads must decrypt, and the writes re-encrypt,
all inside the Firestore transaction. This works (it is client-side compute) but
`FieldValue.increment` is no longer usable on an encrypted balance — the codebase
already does read-then-write for balances, so nothing changes there. The one
place `increment` *is* used is `StatementWriter.applyPayment` on `paidMinor`;
that must convert to read-then-write inside a transaction.

---

## 4. The architecture shift: local-first

E2EE forces a change that is independently correct: **the device becomes the
primary datastore, Firestore becomes an encrypted sync log.**

**Today:** six live `snapshots()` listeners; transactions windowed at 200 rows,
growing by 200; statistics and search computed over that partial window; search
delegated to a Cloud Function.

**After:** a local SQLite mirror (`sqflite`) holds the user's complete decrypted
ledger. The UI reads from it. A sync worker pulls
`where('updatedAt', isGreaterThan: cursor)` from Firestore, decrypts, upserts
locally, and pushes local changes up.

**Sizing.** A transaction is ~400 B in SQLite. There is no media (Cloud Storage
was removed).

| Rows | Local DB | Firestore side (base64 ciphertext, ~1.45×) |
|---|---|---|
| 2,000 | ~0.8 MB | ~1.2 MB |
| 20,000 | ~8 MB | ~12 MB |
| 100,000 | ~40 MB | ~58 MB |

The APK is already 20–24 MB. Data never dominates. This is not a growth risk.

**Initial sync cost.** 20,000 docs = 20,000 Firestore reads on a new device's
first launch — roughly US$0.006 at nam5 pricing. Per device, once. Negligible.

**Writes stay write-through — decide this explicitly.** The mirror is a *read
cache*, not a write buffer. Writes continue to go through
`TransactionWriter.runTransaction` against Firestore exactly as they do today,
then update the mirror. This means **writes require connectivity**, unchanged
from current behaviour. An offline write queue is deliberately out of scope: the
moment writes are queued locally, two devices editing offline both compute
absolute `currentBalanceMinor` from stale reads and the later sync silently
clobbers one of them. Fixing that properly needs per-account operation logs and
conflict resolution — a project in its own right. Do not drift into it by
accident; see §14.

**Sync cursor caveat.** `where('updatedAt', isGreaterThan: cursor)` on a
`serverTimestamp` can skip a document whose write commits with a timestamp
earlier than the highest already seen. Overlap the window — re-pull the last 60
seconds each time — and rely on upserts being idempotent. Cheap, and the
alternative is a permanently missing row.

**Local mirror at rest.** The mirror is plaintext SQLite inside the app sandbox,
protected by full-device encryption plus the existing PIN/biometric lock. This is
the same posture as WhatsApp's `msgstore.db`. SQLCipher is available if the
threat model later includes a jailbroken device with the user's cooperation, but
it is not worth the dependency now. Set iOS `NSFileProtectionComplete` on the DB
file so it is unreadable while the device is locked.

**Bugs this fixes for free.** `hasMoreTransactions`, statistics over a partial
window, and the recent "count the whole month instead of the loaded page" and
"Largest expenses" fixes are all artifacts of the 200-row window. They stop
existing.

---

## 5. Search — what replaces the server

**What dies.** `indexTransaction` (derives `searchTokens[]` from `title`,
`source.label`, `destination.label`, and the rupee integer of `amountMinor`),
`searchTransactions` (the callable), `reindex.ts`, and the composite indexes over
`searchTokens CONTAINS`, `amountMinor DESC`, `date DESC`, `tagId`, `kind`,
`accountIds CONTAINS`.

Worth noting on its way out: `searchTokens` means Firestore's index is *currently*
storing 12-character prefixes of every user's transaction titles and account
labels, and `searchTransactions` returns whole documents verbatim including
`note`. Removing this is a privacy win independent of the rest of the plan.

**What replaces it.** SQL over the local mirror. The existing `search.ts` logic —
filters, sorts, `totals`, `aggregates{byTag, byDay, largest}`, cursor paging — is
pure and portable; port it to Dart over SQLite. `functions/src/search.test.ts`
(362 lines) becomes the specification for the Dart port, so behaviour parity is
testable.

Start with `LIKE` over a few thousand rows — well under a millisecond. Escalate
to an FTS5 virtual table only when a real user is slow. Do not build both.

**Blind indexes / searchable symmetric encryption: explicitly rejected.** HMAC
token indexes leak token frequency (which reveals common merchants), only support
exact match, and add a whole subsystem. With the complete dataset already on the
device, they solve a problem that no longer exists.

**`parseVoiceTransaction` keeps working, with a caveat.** It reads nothing from
Firestore — the client sends the transcript plus account labels and tag names in
the request. That still functions under E2EE because the *client* has plaintext.
But it does send user content to OpenAI. That is a separate disclosure the user
must consent to, and it should be documented in the privacy copy. It is not
broken by encryption; it is simply not covered by it.

---

## 6. Backend inventory: what survives

| Function | Fate |
|---|---|
| `indexTransaction` | **Delete.** Derives search tokens from `title`/labels/amount. |
| `searchTransactions` | **Delete.** Replaced by local SQL. |
| `reindexUser` (CLI) | **Delete.** |
| `parseVoiceTransaction` | **Keep.** No Firestore access; client supplies plaintext. Separate OpenAI disclosure. |
| `generateRecurring` | **Delete the deployed intent.** Not deployed; `recurring_catchup.dart` is the live path and already client-side. |
| `generateStatements` | **Delete.** Not deployed; its own comment flags divergence from the Dart planner. Client-side `statement_catchup.dart` is the live path. |
| `markOverdueStatements` | **Delete.** Pure date comparison, trivially client-side. |
| `deleteAllUserData` | **Keep.** Structural recursive delete, reads no fields. Still deferred per current state. |

Also delete the `summaries` rules block: `firestore.rules` reserves
`users/{uid}/summaries/{id}` for trusted server writes, no function in the
codebase writes it, no Dart reads it, and under E2EE no function ever could.

The three scheduled jobs also iterate `db.collection("users").listDocuments()`
with no pagination — a scaling problem that removing them incidentally solves.

**Net result: the backend reduces to `deleteAllUserData` and
`parseVoiceTransaction`.** Given that Cloud Functions still require the Blaze
plan and only three functions are actually deployed, this is a simplification,
not a sacrifice.

---

## 7. Firestore rules under E2EE

Rules can no longer validate content, because there is no content to validate.
Today they check `validMinor(amountMinor)`, `title is string`, `name is string`,
`kind in [...]`. All of that goes.

Rules reduce to:
- ownership (`isOwner(uid)`) — unchanged, already correct;
- **envelope shape**: `ct is string`, `nonce is string`, `wrappedDataKey is string`,
  `v is int`, `schemaVersion is int` — this is what forces migration completeness
  (§8) and prevents a half-migrated client writing plaintext;
- size caps (`ct.size() < 100000`) to bound abuse;
- append-only on `balanceAdjustments` — unchanged.

**Consequence to accept explicitly:** the server can no longer stop a client from
writing a nonsensical amount. Under E2EE only the client can validate, and the
client is the user's own. Since a user corrupting their own ledger harms only
themselves, this is acceptable — but it must be a stated decision, not an
oversight. The one rule that was doing real work — bounding `amountMinor` on
`recurringRules`, which `generateRecurring` fed into a server-applied balance
mutation — is moot once that function is deleted.

---

## 8. The maintainability answer: client-side migrations

This is the part the operator actually has to live with. **"We shipped a
calculation bug; now every user's ledger needs a fix-up"** — and the server can't
read the ledgers.

The answer: **migrations run on the device, and this codebase already does this.**
`RecurringCatchupService` is exactly the pattern — runs on app open, generates
deterministic idempotent IDs, safe to re-run every launch, advances a marker.
Generalise it.

### The engine

```
users/{uid}/_meta/migrations  →  { appliedVersions: [1,2,3], lastRunAt, appVersion }
```

Every document already carries `schemaVersion`. On app open, after unlock:

1. Read the local `appliedVersions`.
2. For each registered migration not yet applied, in order: decrypt affected
   rows, transform, re-encrypt, write, bump `schemaVersion`.
3. Record the version in `_meta/migrations`.

**Rules for every migration, non-negotiable:**

- **Idempotent.** It will run twice. Two devices will run it concurrently.
- **Guarded by a precondition**, not just a version number — "recompute
  `statementMinor` where `openingMinor` was omitted" should verify the defect is
  present before touching the row, so a re-run on corrected data is a no-op.
- **Batched and resumable.** A user with 20,000 rows must survive the app being
  backgrounded mid-migration.
- **Logged locally** with a before/after summary the user can export (§9).

**Multi-device races.** Two devices running the same migration write the same
result — that is what idempotence buys. Where a migration is *not* naturally
idempotent (anything summing or incrementing), make it so by writing an absolute
computed value rather than a delta. The codebase already prefers read-then-write
absolute balances over `FieldValue.increment`, which is the right instinct here.

**Users who never open the app.** Their data stays at an old `schemaVersion`
indefinitely. Therefore: **the client must dual-read every version it has ever
written.** Model `fromMap()` branches on `schemaVersion`. This is the standing
tax of E2EE and it is real — old read paths cannot be deleted on the server's
schedule, only when telemetry shows no device reports that version any more.
Budget for carrying two or three versions of a read path.

**Both new paths need rules entries.** `users/{uid}/_meta/migrations` and
`config/minSupportedSchema` are denied by default under the current
collection-by-collection rules. Add owner-scoped read/write for `_meta/**` and
public-read / deny-write for `config/**`.

**Prior art.** Standard Notes handles exactly this: on encountering a legacy 003
account it creates a default items key tagged `003`, and on password entry
generates a 004 items key — **both coexist**, so old content stays readable while
new content is written in the new format. That is dual-read, shipped.

**Force-upgrade lever.** Keep a remote-config-style plaintext doc
(`config/minSupportedSchema`) so a client below a floor refuses to write and
prompts for an app update. Without this, a stale device can resurrect old-format
rows after a migration has swept them.

### Comparison: what the operator loses

| Fix type | Before (plaintext) | After (E2EE) |
|---|---|---|
| Bug found in balance math | Admin script over all users, done in minutes | Ship app update; migration lands per user as they open the app; rollout measured in weeks |
| One user reports a wrong total | Open console, look at their rows | Consented diagnostic export (§9) |
| Schema change | Server backfill | Client migration + dual-read |
| Emergency data correction | Direct write | Impossible without the user's device |

That last row is the honest cost. Accept it deliberately: it is the same cost
Signal, Standard Notes, and Bitwarden pay.

---

## 9. Debugging without plaintext

Four mechanisms, in increasing invasiveness:

**1. Structured logs with no content.** Log shapes, counts, IDs, error types —
never `title`, `amountMinor`, or labels. Enforce with a lint rule or a
`Redacted<T>` wrapper on model fields so a stray `toString()` can't leak.

**2. Client-side invariant checker.** The real value. Run assertions on-device
and report only booleans and aggregates:
- `sum(subAccount.currentBalanceMinor)` vs the balance implied by replaying all
  transactions → `balanceMismatch: true, driftMinor: <int>`;
- statement `statementMinor` vs the sum of its `transactionIds`;
- orphan `tagId`/`subAccountId` references;
- duplicate deterministic IDs.

A "Diagnostics" screen shows the user green/red, and the report the operator
receives contains no financial content. This catches the exact class of bug the
question was about, and catches it *before* a user notices.

**3. Consented diagnostic export.** The user taps "Export diagnostics", picks a
scope (a date range, one account), and gets a file they can inspect and then
share. `lib/features/more/export_data.dart` already writes CSV via
`path_provider` + `share_plus` — extend it. The decision to disclose is the
user's, made per incident. This is how Standard Notes and Bitwarden handle
support: the user opts in, per case.

**4. Synthetic reproduction.** Given a redacted invariant report ("drift of
₹1,240 on a credit-card sub-account with 3 statements"), reproduce locally with
`fake_cloud_firestore` and the existing test fixtures. Most calculation bugs
reproduce from shape alone.

---

## 10. The sharing collision — decide, don't drift

`docs/PRD-shared-expenses.md` and the shipped Release 2 code assume plaintext:
`sharedExpenses` and `settlements` are top-level, scoped by `memberUids`, with
`totalMinor` and `amountMinor` readable, and `firestore.rules` validates them
with `validMinor()`. Balances are derived client-side, which helps — but the
amounts themselves are readable by the operator today.

**Recommendation: v1 encrypts personal data only.** Shared collections stay
plaintext, and the friends UI says so in plain language ("expenses you share are
visible to your friends and stored unencrypted"). Users who want full privacy can
simply not use Friends.

**But choose a key design that doesn't foreclose the fix.** That is the entire
reason for the X25519 identity keypair in §3.1: when shared-expense E2EE is
built, the creator generates a content key, seals the expense with it, and wraps
that content key once per participant's public key. No key migration needed —
provided the keypair exists from day one. Generating it costs nothing now and is
expensive to retrofit.

Rejected alternative: encrypting shared data in v1. It needs key distribution,
participant revocation on unfriend, and a rekey story — a whole project, for a
feature whose UI is still 1:1-only.

---

## 11. Recovery, and the thing that must be said out loud

**Setup flow (once, at signup or at E2EE opt-in):**
1. Generate the master key on-device.
2. Wrap it with the device keystore key.
3. Generate a recovery code — 128+ bits, rendered as words or a grouped string.
4. Wrap the master key with `Argon2id(recoveryCode)` and store that blob in
   Firestore.
5. **Force the user to confirm they saved it** — re-entry, not a checkbox.
6. Optionally also wrap with an Argon2id-derived passphrase for day-to-day
   second-device enrolment.

**Argon2id parameters:** reuse the existing `PinService` settings (19456 KiB
memory, 2 iterations, parallelism 1, 32-byte output) — that's the OWASP-suggested
profile and is already proven on-device in this app.

**New device:** sign in (Google or email/password, post-linking), then enter the
passphrase or recovery code to unwrap the master key, then wrap it locally with
that device's keystore.

**Rotation.** Losing a device means re-wrapping the master key under a new
passphrase and revoking the old device's wrap. This does *not* re-encrypt data —
that's the point of the hierarchy. True key rotation (new master key,
re-encrypt everything) is a background migration using the §8 engine, with the
`v` envelope field distinguishing generations.

**The sentence that goes in the UI, verbatim:**

> If you forget your passphrase, lose your recovery code, and lose your devices,
> your data is gone. We cannot recover it. That is what makes it private.

**Optional escape hatch worth offering:** let the user store an
`Argon2id(passphrase)`-wrapped key blob in their own iCloud Keychain / Google
Block Store. Cheap, platform-native, and it converts the most common failure
(replaced phone, forgotten code) into a non-event.

---

## 12. Migrating the existing data

There are few users and one of them is the author, so this can be blunt.

1. **Ship dual-read.** Client reads both plaintext (`schemaVersion < N`) and
   sealed (`v >= 1`) documents. Deploy and let it settle.
2. **Key setup on next launch.** Generate keys, force recovery-code capture.
3. **Encrypt-in-place.** A §8 migration walks every collection under
   `users/{uid}/`, seals each document, batched and resumable. For a few thousand
   rows this is seconds.
   - **Use `set()` full-replace, never `set(merge: true)`.** A merge leaves
     `title`, `note`, `searchTokens`, `accountIds` sitting in plaintext beside the
     ciphertext and defeats the entire migration.
   - **Hard precondition: `indexTransaction` must be undeployed first.** It is an
     `onDocumentWritten` trigger that merges derived plaintext (`searchTokens`,
     `accountIds`) back onto any transaction doc that changes. Run the migration
     while it is live and it re-plaintexts every sealed row as fast as they are
     written. The phasing in §13 orders this correctly — treat it as a gate, not
     a happy accident.
4. **Verify.** The invariant checker (§9.2) must pass post-migration: balances
   and counts identical before and after.
5. **Tighten rules** to require envelope shape once telemetry shows every active
   user has migrated.
6. **Delete the search functions and their indexes.** Removing the composite
   indexes over `searchTokens` also removes the prefix data Google is holding.
7. **Purge the old plaintext.** Firestore keeps no version history, so overwriting
   suffices — but note that a **pre-migration Firestore export or backup, if one
   exists, still contains everything in plaintext.** Delete those explicitly.
   Point 7 is easy to skip and would silently defeat the entire project.

---

## 13. Sequencing

**Phase 0 — Identity (blocker, must land first).**
Auth is anonymous-first with linking deferred. Key recovery and multi-device are
meaningless on an unlinked anonymous identity: lose the device, lose the account
*and* the keys, with no path back. Google and Email/Password providers still need
enabling in the Firebase console. Finish linking, and make linking mandatory
before E2EE setup. Nothing below is safe to ship first.

**Phase 1 — Local-first.**
`sqflite` mirror, delta sync on `updatedAt`, port `search.ts` to Dart over SQLite,
delete `indexTransaction` / `searchTransactions` / `reindex.ts` and their indexes.
Ship this *before* any crypto: it is independently valuable, it removes the
windowing bugs, and it decouples the risky change from the useful one.

**Phase 2 — Crypto core.**
`EnvelopeCodec`, key generation, keystore wrap, recovery code + setup UI,
X25519 identity keypair generated (unused). Tests: round-trip, AAD rejection on
moved ciphertext, nonce uniqueness, wrong-key failure.

**Phase 3 — Encrypt personal data.**
Dual-read, encrypt-in-place migration, verification, rules tightened. Extend
`test_rules/rules.test.js` (19 assertions today) with envelope-shape cases.

**Phase 4 — Operability.**
Migration engine generalised from `RecurringCatchupService`, invariant checker,
diagnostics export, `minSupportedSchema` floor.

**Phase 5 — Deferred.**
Shared-expense E2EE. Only if Friends gets real usage.

---

## 14. Open decisions for the author

1. **Does search have to work across the full history on a cold second device?**
   Local-first means a new device syncs everything before search is complete.
   Acceptable (one-time, seconds) — confirm.
2. **Passphrase *and* recovery code, or recovery code alone?** Recovery code
   alone is simpler and stronger; a passphrase is friendlier for routine
   multi-device use. Recommend: recovery code required, passphrase optional.
3. **Is plaintext `date` acceptable in the envelope?** Keeping it would allow
   server-side date-range sync instead of pure `updatedAt` deltas, at the cost of
   leaking the user's transaction timeline. Recommend **no** — `updatedAt` is
   sufficient and `date` is genuinely sensitive.
4. **Publish the client source?** It is the only thing that meaningfully answers
   "why should I trust your binary". Recommend yes, once E2EE lands.
5. **Confirm writes stay online-only (§4).** Today's behaviour already requires
   connectivity for balance-affecting writes, so this changes nothing — but it
   should be a stated decision rather than an inherited one. Offline editing is
   the natural next request once the ledger is on-device, and it is a much larger
   project than it looks.
6. **Confirm the Friends trade-off in §10** — v1 leaves shared expenses readable.

---

## 15. Rejected, and why

- **Blind indexes / searchable symmetric encryption** — leaks token frequency,
  exact-match only, solves a problem local search doesn't have.
- **Per-field encryption** — more nonces, more ways to be wrong, no benefit once
  the whole document is fetched anyway.
- **Homomorphic encryption for server-side aggregates** — the client already
  computes every aggregate.
- **Deriving keys from the app-lock PIN** — ~20 bits of entropy against an
  adversary holding the ciphertext (§3.2).
- **Server-held escrow key "for support"** — that is the thing being removed.
- **Encrypting shared expenses in v1** — key distribution and revocation are a
  project of their own; the design leaves the door open instead.
