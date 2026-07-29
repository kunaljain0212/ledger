# PRD — Shared Expenses (Release 2)

Status: Draft for design + engineering handoff
Author: Product
Scope: Release 2 of Ledger (Flutter + Firebase)

---

## 1. Executive summary

**Problem.** Ledger users track personal money accurately, but real life is shared: dinners, rent, trips, one person paying for two. Today a user who pays ₹130 for a shared meal must either record ₹130 as personal spending (overstating their spending) or fudge the entry (breaking the ledger). There is no way to track who owes whom, and settling up happens over chat and memory.

**Solution.** Release 2 adds *shared expenses between confirmed friends*. A user marks an expense as shared, picks friends, splits the amount (equal, exact, or ratio), and the app tracks each person's share as an obligation. Each pair of friends has a single running net balance per currency, settled with a "Settle up" action that is neither income nor expense — it is a specialized transfer that clears obligations.

**Value.** Personal analytics stay accurate (you see only *your* share as spending), social debts become visible and auditable, and settling is one action instead of expense-by-expense bookkeeping.

**Recommended Release 2 scope.**
- Reciprocal friend connections via privacy-preserving email invitations (no account enumeration).
- Shared expenses with one payer (the creator) and 1–N registered friends as participants.
- Equal, exact-amount, and ratio splits with deterministic rounding.
- Dispute-based consent: expenses are effective for all participants immediately on creation; any participant can dispute an item until it is settled.
- Per-friend, per-currency net balances; no cross-currency netting or conversion.
- Settlement with counterparty confirmation, FIFO allocation to oldest obligations after mutual offset.
- Confirmed shared balances appear in net worth (toggleable), never in income/expense statistics.

**Most important decisions** (each defended in §8):
1. Invitations never reveal whether an email is registered (privacy-first discovery).
2. Multiple friends per expense are in scope; groups, multiple payers, and non-registered participants are not.
3. Dispute-based consent — expenses post immediately (friendship itself is the consent gate); every expense notifies, and any participant can dispute until settlement. No debt is ever unquestionable.
4. Obligations are the immutable source of truth; friend balances are derived caches.
5. Settlement is a first-class record with linked ledger entries — never income, never expense.
6. Financial history is immutable: edits after settlement become adjustments, deletions become cancellations.

---

## 2. Problem statement

Personal transaction tracking assumes the person who pays is the person who consumed. Shared life breaks this assumption three ways:

1. **Spending distortion.** The payer's analytics show the full outlay, not their share. Monthly budgets, category stats, and savings rate are all wrong.
2. **Invisible debt.** Money owed between people lives nowhere. Users keep mental notes or spreadsheets, and both under- and over-collect.
3. **Settlement corruption.** When a friend pays you back, recording it as "income" inflates earnings; recording their original share as your "expense" double-counts. The existing ledger has no correct place for reimbursement.

Users who care enough to run a personal ledger are exactly the users most annoyed by these distortions. Third-party split apps exist, but they don't connect to the user's real accounts, so the user maintains two disconnected systems.

---

## 3. Goals

Product goals:
- G1: A user can go from "I paid for both of us" to a correct ledger entry, correct personal spending, and a visible friend balance in under 30 seconds.
- G2: Settling a relationship is one flow that clears all underlying obligations deterministically and auditable.
- G3: No shared-expense action ever corrupts income/expense statistics or account balances.

Measurable targets (first 90 days after GA):
- ≥15% of monthly active users create at least one shared expense.
- Invitation acceptance rate ≥50%.
- Dispute rate ≤5% of shared expenses.
- Zero P0 financial-correctness incidents (balance mismatch between derived cache and obligation log).

---

## 4. Non-goals (Release 2)

Explicitly out of scope, deferred deliberately:

- Groups, trips, households (data model keeps `participants[]`, so groups remain possible later).
- Non-registered participants inside an expense (invites to unregistered emails are supported; *sharing an expense with them before they register* is not).
- Multiple payers per expense.
- Payment-provider integration, UPI intents, automatic payment verification.
- Cross-currency conversion, netting, or settlement.
- Expense comments/chat.
- Recurring shared expenses.
- Debt simplification across three or more people ("A pays C instead of B").
- Contact-book synchronization.
- Receipt OCR.
- Percentage split UI (ratio covers it; see §8).

---

## 5. Personas and jobs to be done

**Asha — the meticulous tracker (primary).** 28, salaried, tracks every rupee in Ledger, splits dinners and cab rides with a small circle. JTBD: "When I pay for friends, record it once so my budget stays true and I don't have to remember who owes me."

**Rohan — the casual participant (primary).** 30, uses Ledger lightly, mostly on the receiving end of shared expenses. JTBD: "When Asha adds an expense with me, show me exactly what I owe, let me object if it's wrong, and let me settle everything in one payment."

**Meera — the roommate (secondary).** Shares rent, utilities, groceries with one flatmate; long-running balance that settles monthly. JTBD: "Keep a running tab with one person and settle the net once a month without reconstructing every item."

**Privacy-sensitive user (secondary).** Wants social features without exposing their registration status, balances on lock screens, or profile to strangers.

---

## 6. Product principles

Used to resolve every ambiguity below, in priority order:

1. **Ledger truth first.** Account balances always reflect real cash movement. Analytics reflect personal share. Social debt is a third, separate concept. Never blend them.
2. **Consent over convenience.** No user acquires an unquestionable debt without the chance to review, dispute, or reject it.
3. **Immutable history, explicit corrections.** Financial records are never silently rewritten. Changes are new, linked, visible events.
4. **Plain words.** "You owe ₹500", never "payable". Internals may be double-entry; the UI is conversational.
5. **Deterministic everything.** Rounding, allocation, netting, and conflict resolution have exactly one reproducible outcome.
6. **Server decides shared facts.** Anything touching two users is server-authoritative and idempotent. Offline optimism applies only to single-user drafts.
7. **Privacy by default.** No enumeration, no amounts on lock screens by default, minimal profile exposure.

---

## 7. Terminology

| User-facing term | Internal term | Meaning |
|---|---|---|
| Friend | Connection | A reciprocal, accepted link between two registered users. |
| Invitation | Invitation | A pending request to connect, addressed to an email. |
| Shared expense | SharedExpense | One expense with a payer and 1–N participants with shares. |
| Your share | ParticipantShare | The portion of the total attributed to one participant. |
| Paid by | Payer | The user whose account funded the full amount (creator in R2). |
| Owes you / You owe | Obligation | A directed amount from one user to another arising from one expense share. |
| Net balance | RelationshipBalance | Per friend, per currency: sum of confirmed obligations in both directions. |
| Settle up / Payment | Settlement | A recorded real-world payment that reduces the net balance. |
| Waiting for confirmation | Pending | A settlement awaiting the counterparty's confirmation. |
| Confirmed | Confirmed | An expense share in effect (default on creation) or a settlement confirmed by the counterparty. |
| New | Unreviewed (UI flag) | A confirmed share the participant hasn't opened yet; purely informational badge. |
| Needs review / Disputed | Disputed | Participant contests the item; excluded from settleable balance. |
| Partially settled / Settled | — | Obligation reduced partly / to zero by settlement allocations. |
| Cancelled | Cancelled | Voided by creator; history retained. |
| Adjustment | Adjustment | A linked correction to an already-settled item. |

---

## 8. Recommended product model

### 8.1 Relationships — "Friends", reciprocal, accept-first

- Term: **Friend**. Warmer than "connection"; this is a consumer app for people who eat dinner together. Internal entity name is `Connection`.
- Friendships are **reciprocal** and require **explicit acceptance** before any expense can be shared. Sharing with a pending invite is not allowed — consent principle.
- Only **registered users** can be participants in R2. Inviting an unregistered email is supported: the invite email carries an install/sign-up link, and the connection request appears after registration.
- Friends can be **removed** (history and balances survive, read-only relationship, settlement still possible) and **blocked** (all interaction frozen; see §8.9). Removed friends can reconnect via a fresh invitation. Blocked users cannot send invitations to the blocker.
- **Nickname:** deferred. Registered display name is shown. (Fast-follow; trivial, purely local.)
- **Email visibility:** after connecting, each side sees the other's display name, photo, and email. Email is what they typed to connect, so hiding it adds nothing; it also disambiguates two friends named "Rohan".

Why not one-directional follows or open search: this feature creates financial records in another person's ledger. Mutual opt-in is the minimum trust gate.

### 8.2 Discovery — invitations without enumeration

**Chosen model: blind email invitation.** The sender types an email and sends an invitation. The app responds identically whether or not that email has an account:

- Sender sees: "Invitation sent to r***n@gmail.com" — status `Invited`. Never registration status, never name, never photo.
- If registered: recipient gets an in-app request + push showing the *sender's* name, photo, and email, with Accept / Decline / Block options. Decline is silent — sender's invite simply expires ("didn't hear back" state); we never confirm an active decline, which would leak that the account exists and is attended.
- If not registered: recipient gets one invitation email with a sign-up link. No reminder emails in R2.

Rejected alternatives: exact-email *search* (returns "found/not found" → enumeration oracle); contact-book sync (heavy permission, privacy cost, deferred); usernames/handles (new identity concept, deferred); QR/invite links (good fast-follow for in-person adds, not required for MVP).

Controls: invitations expire after **30 days**; duplicates to the same email are collapsed into one open invite (re-send resets expiry, max 1 re-send per 7 days); sender can revoke a pending invite; rate limit **10 invitations/day, 30/week per user** (server-enforced); recipient can block sender from the request itself, which silently drops all future invites from that sender.

### 8.3 Participants — multiple friends, single payer

- One shared expense supports the payer plus **1–10 confirmed friends** as participants. The requirement's core scenario is 1:1, but "dinner for four" is the second-most-common case and the marginal product complexity (a multi-select and N split rows instead of 1) is small. Capping at 10 keeps UI and fan-out bounded.
- **Payer = creator, always, in R2.** "My friend paid but I'm logging it" is deferred: it lets a user create a *receivable against themselves in someone else's favor*, which is fine, but it also lets them assert someone else's cash outflow — a heavier consent problem. Data model stores `payerId` explicitly so this and multiple payers unlock later without migration.
- There is no group entity. Each participant's share creates an independent pairwise obligation to the payer. Meera's dispute never affects Rohan's share.

### 8.4 Splits

R2 supports three methods; the split builder is one screen with a method segmented control.

- **Equal** (default): total divided by participant count (payer included by default; payer can be excluded by setting their share to 0 via the "I'm not part of this" toggle, or by an exact split).
- **Exact amounts:** editable amount per row; live validator shows remaining/over amount; save disabled until Σ shares = total.
- **Ratio (shares):** positive integer weight per row (default 1 each), e.g. `1:1:2`. Amount_i = total × w_i / Σw, rounded per the rule below.
- Percentage: not a separate mode — a 25/25/50 percentage *is* a 1:1:2 ratio. Deferred.

**Validation rules:**
- Σ shares = total, exactly, in smallest currency units. Enforced client-side and server-side.
- Shares ≥ 0. Zero share allowed only for the payer (payer treated others); a non-payer participant with zero share must simply be deselected.
- Ratio weights are positive integers 1–999.
- Editing the total re-runs the split: equal and ratio recalculate automatically; exact amounts keep entered values and re-open the validator ("₹70 left to assign").

**Deterministic rounding (ROUND-RULE):** compute each share in smallest currency units by floor division; assign the entire remainder to the **payer's share**. Example: ₹100.00 equal among 3 → participants get ₹33.33 each, payer gets ₹33.34. Rationale: the payer created the expense, the bias is against the creator (abuse-safe), and it is trivially explainable — the UI shows "Rounding: +₹0.01 added to your share." For ratio splits the same rule applies after floor-dividing each weighted share. If the payer has a 0 share, remainder goes to the first-selected participant and is labeled identically.

- **Remembering previous split:** creating a new shared expense with the same participant set pre-fills the last-used method (not amounts). Cheap, high value.

### 8.5 Consent — dispute-based (chosen)

Rejected alternatives: *per-expense approval* (opt-in accept) — accurate but does not scale; flatmates logging dozens of shared expenses a week would face an endless approval queue, and settlement would stall behind unreviewed items. *Unreviewable automatic posting* — violates principle 2.

**Chosen model — post immediately, dispute to object:**
1. Accepting a friend request **is** the consent to receive shared expenses from that friend. That is the trust gate; per-item approval is not required.
2. On creation, each participant's share is immediately **Confirmed**: it counts in their net balance, personal spending analytics (own share, dated to the expense date), and net worth. Every participant is notified, and unopened items carry a "New" badge.
3. A participant can **Dispute** any of their shares (optional note) at any time until a settlement allocation touches it. Disputing removes the share from the settleable balance, their analytics, and net worth until resolved.
4. **Dispute resolution:** the creator sees the dispute and either edits the expense (participants notified with a diff; the disputing participant's share returns to Confirmed only when they withdraw the dispute or the edit resolves it — withdrawal is explicit) or cancels it. No arbitration; disputed items never settle until the two humans converge.
5. Safety valves that keep debt questionable: creation notification to every participant, one-tap dispute, full audit trail, remove/block. A per-friend **"require my approval"** toggle (restoring opt-in review for cautious users) is a fast-follow, off by default.

Expense states: `Draft(local) → Confirmed → PartiallySettled → Settled`, with `Disputed` reachable from Confirmed (before any settlement allocation), `Cancelled` reachable by creator from Confirmed/Disputed (never from Partially/Settled — those need adjustments), and `Adjusted` as a flag on settled items that received corrections.

### 8.6 Accounting model (summary — full spec in §9)

- **Three ledgers, never blended:** account ledger (full cash movement), personal analytics (own share only), social balance (obligations between people).
- Payer of ₹130 with ₹100 share: account −₹130 (one account entry, linked to the shared expense); personal spending +₹100; receivable +₹30 per friend share.
- Participant with ₹30 share: no account change; personal spending +₹30 immediately on creation (attributed to the expense's original date); payable +₹30.
- **Representation:** obligations are derived from shared-expense participant shares (source of truth = the immutable obligation/event log). Per-friend, per-currency balances are **cached, server-computed** values. There are *no* user-visible "Receivable/Payable accounts" in the Accounts UI — shared balances live in the Friends area, and confirmed totals surface as two lines in net worth: "Owed to you" (asset) and "You owe" (liability), controlled by a setting **"Include shared balances in net worth"**, default ON. Disputed amounts never affect net worth.
- **Settlement is a Settlement record** with linked account entries (money out of debtor's chosen account, money into creditor's chosen account). Those entries are typed `settlement`, behave like transfers in statistics (excluded from income and expense), and are excluded from spending analytics entirely.

### 8.7 Netting and allocation

Balance per friend per currency = Σ confirmed obligations (A→B) − Σ confirmed obligations (B→A) − Σ confirmed settlement allocations.

When a settlement of amount S is confirmed against a net balance:
1. **Mutual offset first:** obligations in the smaller direction are offset against oldest obligations in the larger direction, oldest-first on both sides. Offsets are recorded as allocation entries of type `offset` (auditable — "₹300 of this was cancelled out by expenses where you paid").
2. **Payment allocation second:** the paid amount S is allocated to remaining open obligations **oldest-first (FIFO by expense date, then creation time)**, marking each `Settled` or `PartiallySettled`.

FIFO chosen over user selection (too fiddly for a net-balance product) and proportional (leaves everything eternally "partially settled"). Offsets and allocations are computed server-side at settlement-confirmation time, atomically, and are immutable once written.

Overpayment: a settlement may exceed the amount owed, capped at (owed + ₹10,000-equivalent guard? no — simpler): settlement amount may exceed the net balance; the excess flips the balance direction and is stored as a `credit` allocation (shown as "Rohan overpaid ₹70 — Asha now owes ₹70"). Crossing zero is allowed and explicit in the confirmation review.

### 8.8 Multi-currency

One balance **per friend per currency**, displayed as separate rows ("Rohan owes you ₹500 · You owe Rohan $20"). Settlements must be in the currency of the balance they settle. No conversion, no cross-currency netting in R2. Manually-entered FX and gain/loss handling are future work; doing it half-right corrupts trust in the numbers.

### 8.9 Removal, blocking, deletion (summary — details §17, §18)

- **Remove friend:** relationship → `Removed`. History and balances remain visible to both; no new shared expenses; settlement and confirmation of existing items still allowed (debt must remain payable). Re-invite allowed.
- **Block:** everything Removed does, plus: no invitations, no settlements, no notifications from the blocked user; balance frozen and visible with "blocked" state. Blocking is unilateral and not announced.
- **Account deletion with open obligations:** the deleting user is warned and shown balances; deletion proceeds anyway (legal right). Counterparty keeps the full expense/settlement history with the deleted user shown as "Deleted user"; the balance remains visible, marked unrecoverable in-app.

### 8.10 Notifications and privacy (summary — matrix §20)

Push + in-app for: request received/accepted, expense added/edited/disputed/cancelled, settlement recorded/confirmed/rejected. Lock-screen payloads default to **no amounts and no names** ("New shared expense" / "Payment update"); a setting "Show details in notifications" opts into full copy. Per-friend mute suppresses push (in-app remains).

---

## 9. Accounting model (specification)

Monetary values use the existing precision-safe representation (minor units). All examples: Asha pays ₹130 from HDFC Savings; Asha share ₹100, Rohan share ₹30.

### 9.1 Effects table — expense lifecycle

| Action | Payer account | Payer personal spending | Payer receivable | Participant personal spending | Participant payable | Net worth (both) | Category stats | Friend balance |
|---|---|---|---|---|---|---|---|---|
| Create shared expense | −130 (HDFC) | +100 (Dining) | +30 confirmed | +30 (own tag, dated to expense date) | +30 confirmed | Asha assets +30; Rohan liabilities +30 (if setting ON) | Payer: 100 Dining; Rohan: 30 own tag | +30 confirmed (Rohan → Asha) |
| Participant disputes | — | — | 30 → disputed (out of balance) | −30 (removed) | disputed | Reverted to pre-creation | Reverted for participant | Excluded, flagged |
| Dispute withdrawn / resolved | — | — | +30 confirmed | +30 restored | confirmed | Restored | Restored | +30 confirmed |
| Creator cancels (pre-settlement) | +130 reversal or entry voided per existing ledger audit pattern; personal 100 removed | −100 | removed | removed | removed | Reverted | Reverted | Removed, audit entry kept |
| Creator edits amount/split (material) | Account entry updated to new total | Updated | Recomputed, stays confirmed | Recomputed at new share, stays confirmed | Recomputed | Recomputed | Recalculated | Recomputed; participants notified with diff, dispute available |

### 9.2 Effects table — settlement (Rohan pays Asha ₹30 by UPI)

| Action | Rohan account | Asha account | Income/expense stats | Payable/receivable | Friend balance |
|---|---|---|---|---|---|
| Rohan records settlement (source: Rohan's bank) | −30, entry type `settlement` | — | None, ever | Unchanged (settlement pending) | Shows "₹30 payment pending confirmation" |
| Asha confirms (destination: Asha's bank) | — | +30, entry type `settlement` | None | Rohan payable −30; Asha receivable −30 | 0; obligations marked Settled via FIFO allocations |
| Asha rejects | Rohan's entry auto-voided with audit note (his cash record was optimistic; he may re-record as untracked) | — | None | Unchanged | Pending flag cleared, "payment rejected" event |
| Cash / outside-app settlement | Optional: "don't touch my accounts" skips account entries on either side | same | None | Reduced on confirm | Reduced on confirm |

**Invariant statements:**
- INV-1: A settlement never creates income or expense entries. Statistically it is a transfer-class event.
- INV-2: Reimbursement received is never income; the original shared expense is never re-expensed to the participant beyond their share.
- INV-3: Account ledger Δ always equals real cash movement chosen by that user; personal spending Δ always equals own confirmed share; friend balance Δ always equals obligation/allocation log.
- INV-4: Refund on a settled shared expense = new adjustment record (negative shares), never mutation of history.
- INV-5: Every state transition writes an audit event (actor, timestamp, before/after amounts).

### 9.3 Edits after settlement

Settled or partially settled expenses are locked. Correction path: creator issues an **Adjustment** — a linked delta record ("Original ₹500, adjusted +₹200") that behaves like a new share under dispute-based consent: effective immediately, participant notified with the delta, disputable until allocated. It creates new obligations (or credits, if negative). Historical settlement allocations are **never rewritten**. The expense shows state `Settled · Adjusted` with the chain visible in audit history.

---

## 10. State models

### 10.1 Friendship

| From | Action (actor) | To |
|---|---|---|
| None | Send invite (A) | InvitationSent(A→B) / InvitationReceived for B |
| InvitationSent | Revoke (A) / Expire (system, 30d) / Decline (B, silent) | None |
| InvitationReceived | Accept (B) | Connected |
| InvitationReceived | Block (B) | Blocked(B blocks A) |
| Connected | Remove (either) | Removed |
| Connected | Block (either) | Blocked |
| Removed | New invite + accept | Connected |
| Blocked | Unblock (blocker) | Removed (must re-invite) |

### 10.2 Shared expense (per participant share)

| From | Action (actor) | To |
|---|---|---|
| LocalDraft | Save online (creator) | Confirmed (server ack) / Failed (rejected) |
| LocalDraft | Sync fails permanently | Failed (creator-only, retry/discard) |
| Confirmed | Dispute (participant) | Disputed |
| Disputed | Withdraw dispute (participant) | Confirmed |
| Disputed | Edit (creator) | Disputed (participant notified; withdraws if satisfied) |
| Confirmed / Disputed | Cancel (creator) | Cancelled |
| Confirmed | Settlement allocation < share | PartiallySettled |
| Confirmed / PartiallySettled | Allocations = share | Settled |
| Settled / PartiallySettled | Adjustment issued (creator) | + Adjusted flag (delta share is itself Confirmed/Disputable) |

Not allowed: dispute after any allocation exists (use adjustment request → creator issues adjustment); cancel after allocation; edit by non-creator; any system transition that resolves a dispute without the disputing participant's action.

### 10.3 Settlement

| From | Action (actor) | To |
|---|---|---|
| Draft | Submit (initiator) | PendingConfirmation |
| PendingConfirmation | Confirm (counterparty) | Confirmed (allocations written atomically) |
| PendingConfirmation | Reject (counterparty) | Rejected |
| PendingConfirmation | Cancel (initiator) | Cancelled |
| Submit fails permanently | — | Failed (initiator retries; idempotency key prevents dupes) |
| Confirmed | Reverse (mutual: one requests, other confirms) | Reversed (allocations undone via compensating entries) |

Either party can initiate: debtor via **Settle up** (primary), creditor via **Record payment received**. The non-initiator always confirms.

---

## 11. User stories

- US-01: As a user, I can invite a friend by email without learning whether they already use Ledger.
- US-02: As a recipient, I can accept, decline (silently), or block an incoming request.
- US-03: As a user, I can see my friends, each with per-currency net balances and new/disputed indicators.
- US-04: As a payer, I can mark an expense shared, pick 1–10 friends, and split equally, by exact amounts, or by ratio, with live validation and visible rounding.
- US-05: As a participant, a new shared expense appears immediately in my balance and spending, marked "New", with the payer, total, my share, date, and title.
- US-06: As a participant, I can dispute any of my shares with a note, and withdraw the dispute later.
- US-07: As either party, I can open a friend and see net balance, disputed items, and full activity.
- US-08: As a debtor, I can settle the full net amount or a partial amount from a chosen account, cash, or "outside tracked accounts".
- US-09: As a creditor, I can record a payment received and must confirm payments the debtor records.
- US-10: As a creator, I can edit an unsettled expense (participants are notified with a diff and may dispute) or cancel it (audit retained).
- US-11: As a user, I can remove or block a friend; balances and history survive; new activity stops.
- US-12: As an offline user, my shared-expense draft saves locally and syncs later; if it's rejected (e.g., I was blocked), I'm told and the draft returns to me.
- US-13: As a user, I control notification detail on lock screen and can mute a friend.
- US-14: As a user, I can export shared records with my other CSV exports.

## 12. End-to-end user flows

Format per flow: Entry → Pre → Steps → Validation → Success / Failure → Notify → Financial → Audit.

**F1 Send friend request.** Entry: Friends tab → "Add friend". Pre: signed in, under rate limit. Steps: type email → optional note → Send. Validation: email format; not self; not already friend/pending; not blocked-by (silently accepted and dropped). Success: "Invitation sent" row. Failure: offline (queued? no — invitations require server; show retry), rate-limited message. Notify: recipient (in-app+push if registered; email if not). Financial: none. Audit: invitation created.

**F2 Accept friend request.** Entry: notification or Friends → Requests. Steps: view sender name/photo/email → Accept. Success: Connected; both get confirmation. Decline: request disappears for B; A sees invite eventually expire (no active signal). Block: drops request, suppresses future invites.

**F3 Create equal shared expense.** Entry: Add Expense → "Split with friends" toggle. Pre: ≥1 friend, online-or-offline (draft). Steps: normal expense fields (amount, account, tag, date, title) → toggle on → pick friends → method Equal (default) → review rows incl. rounding note → Save. Validation: §8.4. Success: expense saved; account −total; own spending +own share; obligations confirmed for all participants. Failure: sync fail → Failed state in creator's activity with retry. Notify: each participant. Audit: created event with full split snapshot.

**F4 Exact split.** Same as F3; method Exact; validator shows "₹x remaining"; Save disabled until zero.

**F5 Ratio split.** Same; integer weights; preview shows computed amounts + rounding assignment.

**F6 View incoming expense.** Entry: push → expense detail (participant view). Shows payer, total, your share, split method, date, status; "New" badge clears on open. Share is already in effect (balance, analytics, net worth). Actions: Dispute(+note) / nothing. No accept step exists.

**F7 Dispute / withdraw.** From F6 or later (until allocation exists). Note optional. Creator notified; item excluded from settleable balance, analytics, and net worth. Participant can withdraw the dispute anytime (restores everything).

**F8 Edit shared expense (creator).** Material fields (amount, split, participants, date, currency, payer-account? account is payer-private — not material to others; amount/split/participants/currency/date are material): shares recomputed and remain confirmed; every participant notified with a diff view ("₹500 → ₹700; your share ₹250 → ₹350") and can dispute. Non-material (title, note, payer's own tag/account): applied, participants notified ("details updated"). No edit requires re-approval; the dispute path is the objection mechanism.

**F9 Cancel shared expense (creator).** Confirm dialog → Cancelled; obligations removed; participants notified; record remains visible struck-through with audit.

**F10 View friend balance.** Friends tab → friend. Shows per-currency net ("Rohan owes you ₹500"), disputed line, "New" count, activity list, Settle up / Record payment buttons.

**F11 Settle (partial or full).** Entry: friend detail → Settle up (debtor). Steps: amount (default = full confirmed net; editable down/up) → method (Bank account picker / Cash account / Outside tracked accounts) → optional note/reference → Review (shows which expenses will clear, FIFO preview, over-payment warning if crossing zero) → Submit. Disputed items are automatically excluded from the settleable amount (shown as an info line). Success: settlement PendingConfirmation; debtor's account entry written (unless outside-app). Failure: server reject (stale balance → refreshed review), offline (settlements require connectivity — button disabled offline with explanation). Notify: creditor. Audit: settlement submitted.

**F12 Record payment received (creditor).** Mirror of F11; destination account picker; debtor must confirm; on confirm debtor optionally picks source account for their own ledger (or outside-app).

**F13 Confirm / reject settlement.** Entry: notification → settlement detail. Confirm: pick receiving (or sending) account or outside-app → allocations written atomically → both see Settled items. Reject: reason optional → initiator notified; initiator's optimistic account entry voided with audit note. Duplicate guard: if a settlement in the same direction, same currency, within ±10% amount is already PendingConfirmation, both creation paths warn "A similar payment is already waiting — is this the same one?" with option to view it instead.

**F14 Remove friend / F15 Block.** Friend detail → overflow. If open balance: warning "₹500 is still owed — this won't erase it; you can still settle." Block adds report option (categories: spam, harassment, fraud) → report stored server-side for review.

**F16 Resolve sync failure.** Activity shows Failed badge → detail explains cause (blocked, removed, validation) → Retry / Discard / Convert-to-personal (for a rejected shared expense, offer keeping it as a personal expense of the full amount or own share — user chooses; default own share? No: default full amount, since their account really moved by the full amount).

---

## 13. Information architecture

Recommended name: **Friends** (the people are the anchor; "Shared"/"Balances" describe mechanics, not the mental model "what's up between me and Rohan").

Placement:
- New **Friends** destination in the app's More/section navigation (top-level tab only if nav has room; do not displace existing tabs in R2).
- **Home:** a compact "Friends" card — "Owed to you ₹530 · You owe ₹200 · 2 need review" → Friends overview.
- **Add Transaction (expense only):** "Split with friends" toggle inline.
- **Transaction Details:** shared badge + participants + per-person status; deep link to expense's shared detail.
- **Notifications:** deep links to request, expense, settlement details.
- Income and transfers cannot be shared.

---

## 14. Screen inventory

Global requirements for **every** screen: purpose stated below; loading = skeleton rows; offline = cached data + banner, write actions disabled where server-required; error = inline retry; accessibility = all statuses conveyed by icon + text (never color alone), dynamic type, screen-reader labels including amounts and direction ("Rohan owes you five hundred rupees").

### Friends & invitations
1. **Friends overview** — per-friend rows (avatar, name, per-currency net, new/disputed badge), totals header ("Owed to you / You owe"), Requests entry, Add friend FAB. Empty state: explainer + Add friend. Primary: Add friend.
2. **Add friend / Send invitation** — email field, note, Send. Error: rate limit, invalid email, already connected.
3. **Invitations list** — Sent (revoke, re-send) and Received (accept/decline/block) tabs.
4. **Request detail** — sender profile, Accept primary, Decline, Block & report.
5. **Friend detail (relationship)** — net balance header per currency, pending/disputed sub-lines, activity timeline, Settle up / Record payment, overflow: Remove, Block, Mute notifications. Permission diff: identical for both sides except action labels flip by debt direction.
6. **Remove / Block confirmations** — open-balance warning states.
7. **Blocked users list** (Settings) — unblock.

### Shared-expense creation
8. **Add Expense (extended)** — "Split with friends" toggle.
9. **Participant picker** — searchable friend multi-select (≤10), disabled rows for removed/blocked with reason.
10. **Split builder** — method control (Equal / Exact / Ratio), per-participant rows (avatar, share amount, weight field for ratio), live total validator, rounding note, "I'm not part of this" payer toggle. Primary: Done.
11. **Review & save** — summary: total, account, your share/spending impact, each friend's share, "friends will be notified". Primary: Save.
12. **Sync-failed state** — in activity + expense detail: cause, Retry / Discard / Keep as personal.

### Shared-expense details
13. **Expense detail — creator view** — split table with per-participant status chips (Confirmed/Disputed/Partially settled/Settled), Edit, Cancel, audit history link.
14. **Expense detail — participant view** — your share emphasized, payer info, Dispute action, settlement progress bar when partially settled, "New" badge handling.
15. **Dispute sheet** — optional note, consequence copy ("removed from your balance and spending until resolved"); withdraw-dispute state.
16. **Edit flow** — material-change warning ("Everyone will be asked to confirm again"), diff preview on save.
17. **Audit history** — chronological event list (created, edited with diffs, disputed, dispute withdrawn, allocations, adjustments).
18. **Adjustment flow** (settled items) — delta amount + reason → effective immediately, participant notified, disputable.

### Balances & activity
19. **All balances view** (Friends overview doubles as this) — filters: Owe you / You owe / New / Disputed.
20. **Shared activity list** — cross-friend feed, filters (open / settled / disputed / needs action), per-currency sections. Empty states per filter.

### Settlement
21. **Settle up** — amount (prefilled net, editable), currency picker if multiple balances, method: account / cash account / outside tracked accounts, note/reference field.
22. **Settlement review** — FIFO allocation preview ("clears Dinner ₹500 · partially clears Cab ₹300 of ₹500"), offset explanation when bidirectional, cross-zero warning, duplicate warning state.
23. **Pending confirmation** — both sides see status; initiator can cancel.
24. **Confirm receipt / Confirm payment** — account picker for confirmer, Confirm / Reject(+reason).
25. **Settlement detail** — status, amounts, accounts (own side only — never show the other person's account names), allocations, note, audit; Reverse action (mutual).

### Notifications & settings
26. Notification center integration (existing) with new categories.
27. **Shared notification preferences** — per-event toggles, per-friend mute, "Show details in notifications" (lock-screen privacy, default off).
28. **Privacy & data** — export shared records (CSV rows carry shared metadata), blocked users, "Include shared balances in net worth" toggle.

---

## 15. Design brief

Principles:
- **Direction is the message.** Every balance states who owes whom in words, colored (green owed-to-you / amber you-owe) *and* signed/labeled — never color alone.
- **Three-number discipline.** Anywhere money appears, be explicit which of the three it is: cash moved, your share, or owed between people. Never show an ambiguous amount.
- **Disputed ≠ settled fact.** Disputed items get a persistent banner treatment and are visibly excluded from balances; settlement-pending amounts use outline/secondary treatment with the word "pending". "New" badges are informational only and never alter amount styling.
- **Net first, items second.** Friend detail leads with one big net figure per currency; the item list is supporting evidence.
- **Split builder:** one screen, segmented method control, rows recalc live, validator is a persistent footer (remaining amount counts down to ₹0 and turns into the Save affordance). Rounding assignment always visible, never silent.
- **Settlement confirmation** is a moment of trust: review screen reads like a receipt; confirmed state is celebratory but restrained; the FIFO "what this clears" list makes allocation legible.
- **Audit history** is reachable from every financial object in ≤2 taps.
- Platform: follow existing app patterns; standard iOS/Android conventions for sheets and dialogs; light/dark parity; RTL-safe; WCAG AA contrast; all interactive rows ≥44pt.

Required reusable components: friend avatar (+initials fallback), friend selector chip list, invitation status pill, shared-expense badge (for transaction lists), split-method segmented control, participant split row (avatar + amount + status), editable amount row, ratio weight stepper, split-total validator footer, net-balance header (per-currency stack), owes-you / you-owe balance cards, pending-balance indicator, status chips (New/Confirmed/Disputed/Partial/Settled/Cancelled), dispute action + withdraw control, dispute banner, activity timeline item, settlement review receipt, settlement status tracker, per-currency balance row, sync-status badge, duplicate-payment warning card.

---

## 16. Functional requirements (testable, stable IDs)

**Friends**
- FRIEND-001: Users connect only via invitation + explicit acceptance; no shared expense may reference a non-Connected user at creation time (server-enforced).
- FRIEND-002: Invitation responses are byte-identical whether or not the target email is registered.
- FRIEND-003: Invitations expire 30 days after (re)send; max 1 re-send per open invite per 7 days.
- FRIEND-004: Server rejects >10 invitations/day or >30/week per sender.
- FRIEND-005: Decline is never signaled to the sender.
- FRIEND-006: Remove keeps history/balances readable and settlement functional; blocks new expenses.
- FRIEND-007: Block prevents invitations, expenses, settlements, reminders, and notifications from blocked user; not announced.

**Splits**
- SPLIT-001: Server rejects any expense where Σ participant shares ≠ total in minor units.
- SPLIT-002: Equal/ratio remainders assign to payer's share (or first participant if payer share is 0) and the assignment is displayed pre-save.
- SPLIT-003: Ratio weights: integers 1–999; shares computed by floor division + SPLIT-002.
- SPLIT-004: Non-payer shares must be > 0; payer share ≥ 0.
- SPLIT-005: Max 10 participants + payer; participants must be Connected friends of the creator.

**Consent**
- CONSENT-001: Shares are Confirmed at creation; every participant is notified and the item carries an unreviewed "New" badge until opened.
- CONSENT-002: Only the affected participant can dispute or withdraw the dispute on their share; disputes are allowed anytime before a settlement allocation touches the share.
- CONSENT-003: Disputed shares are excluded from settleable balance, the participant's analytics, and net worth until the participant withdraws the dispute.
- CONSENT-004: Material edits (amount, split, participants, date, currency) recompute shares in place and notify every participant with a diff; no re-approval step exists.
- CONSENT-005: No system transition ever resolves a dispute without the disputing participant's explicit action.

**Balance**
- BALANCE-001: One balance per (friend, currency); no cross-currency aggregation anywhere.
- BALANCE-002: Balance = confirmed obligations both directions minus confirmed allocations; server-computed; client cache must reconcile on sync.
- BALANCE-003: Confirmed balances appear in net worth as "Owed to you"/"You owe" when the setting is ON (default ON).

**Settlement**
- SETTLE-001: Settlements never create income or expense entries; account entries are type `settlement`, excluded from spending/income statistics and category analytics.
- SETTLE-002: Every settlement requires counterparty confirmation before allocations are written.
- SETTLE-003: Allocations: mutual offset oldest-first, then FIFO by expense date; written atomically with confirmation; immutable thereafter.
- SETTLE-004: Partial settlements allowed from ₹0.01 up; amounts above net balance allowed with explicit cross-zero warning and create a credit allocation.
- SETTLE-005: A rejected settlement voids the initiator's optimistic account entry with an audit note.
- SETTLE-006: Duplicate guard: creating a settlement while one is PendingConfirmation in the same direction/currency triggers a warning with link to the existing one.
- SETTLE-007: "Outside tracked accounts" settles the obligation without account entries for that side.
- SETTLE-008: Confirmed settlements can only be undone via mutual Reverse, producing compensating entries.

**Editing/lifecycle**
- EDIT-001: Only the creator edits or cancels an expense; never after any allocation exists (adjustment path instead).
- EDIT-002: Cancellation retains the record and audit trail; balances recomputed.
- EDIT-003: Adjustments to settled expenses are separate delta records under dispute-based consent (effective immediately, disputable); original allocations untouched.

**Notifications**
- NOTIF-001: Events per §20 delivered in-app always, push per preference; lock-screen payload has no amounts/names unless "Show details" is ON.
- NOTIF-002: Per-friend mute suppresses push, not in-app.
- NOTIF-003: Notifications deduplicate per (event, object, recipient); edits collapse to latest.

**Privacy/safety**
- PRIVACY-001: Analytics events contain no amounts, emails, names, titles, or friend identifiers (opaque ids only, no linkage export).
- PRIVACY-002: A user sees only their own account names/entries; the counterparty's chosen accounts are never exposed.
- PRIVACY-003: Report on block stores category + reporter + reported ids server-side.
- PRIVACY-004: Shared expenses carry no image attachments in Release 2 (the app currently has no receipt/attachment feature); if attachments return later, sharing them with participants requires an explicit product decision.

**Offline**
- OFFLINE-001: Shared-expense creation works offline as a local draft against cached friends; syncs with client-generated idempotency key.
- OFFLINE-002: Invitations, disputes, settlements, confirmations require connectivity; UI disables with explanation offline.
- OFFLINE-003: Server rejection of a synced draft surfaces a Failed state with Retry / Discard / Keep-as-personal.
- OFFLINE-004: All mutating shared APIs are idempotent by client operation id; retries never duplicate.

---

## 17. Business rules

1. Friendship: reciprocal; required for participation; Removed permits settlement of existing debt only; Blocked permits nothing new.
2. Eligibility: participants = Connected registered users at creation time; later removal/blocking does not evict them from existing expenses.
3. Ownership: creator = payer = only editor/canceller. Participants own only their dispute action and their personal tag.
4. Split validation & rounding: SPLIT-001..005.
5. Consent: CONSENT-001..005. Shares are effective at creation; dispute is the objection mechanism; disputed items are excluded from settlement automatically.
6. Editing/deletion: EDIT-001..003; no deletion, only cancellation.
7. Netting: offsets computed only at settlement confirmation, oldest-first, recorded as allocations.
8. Allocation: FIFO by expense date then created-at; deterministic and server-computed.
9. Statistics: account ledger = cash; analytics = own confirmed share at expense date; settlements/transfer-class excluded from income & expense everywhere (monthly spend, category, cash-flow treats settlements like transfers, largest expenses uses personal share, savings rate unaffected by settlements, exports include all rows with type + share metadata).
10. Tags: creator's tag is a default suggestion; each participant picks/edits their own tag privately; no cross-user tag propagation. Titles/descriptions are shared verbatim.
11. Currency: expense currency fixed at creation (material field); balances and settlements per currency.
12. Account deletion: warn on open balances; counterparty retains history as "Deleted user"; deleted user's personal data removed per retention policy; obligation records anonymized, not erased (counterparty's financial history is their data too).

---

## 18. Edge-case matrix

| # | Scenario | Expected behavior | Message | Financial effect | Audit | Notification | Recovery |
|---|---|---|---|---|---|---|---|
| 1 | Unequal split ₹130/₹100/₹30 (Scenario 1) | Per §9.1/9.2 walkthrough | standard | as specced | full | add → settle chain | — |
| 2 | Reciprocal netting (Scen. 2: A paid 1000/B-share 500; B paid 1400/A-share 700) | Net: A owes B ₹200. Settle ₹200 → offset ₹500 vs ₹500 of B's receivable oldest-first, payment ₹200 clears rest; both items Settled | Review shows offset + payment lines | Only ₹200 cash moves | offset + payment allocations | settle chain | — |
| 3 | 3-way ₹1000 equal (Scen. 3) | Shares 333.33/333.33/333.34-to-payer, all confirmed at creation; Meera disputes → Rohan ₹333.33 stays confirmed; Meera ₹333.33 excluded | Dispute banner on expense | Payer analytics ₹333.34; Meera analytics reverted | dispute event | dispute → creator | edit, cancel, or Meera withdraws |
| 4 | Partial settlement ₹400 of ₹1000 (Scen. 4) | FIFO: oldest expense(s) settled, next partially | "₹600 remaining" | allocations written | yes | confirm chain | settle rest later |
| 5 | Edit after creation 500→700 (Scen. 5) | Shares recompute in place (250→350), stay confirmed; diff notification to Rohan | "Asha changed this expense: your share ₹250 → ₹350" | balance/analytics updated immediately | edit diff stored | edited → participant | dispute if wrong |
| 6 | Edit after settlement (Scen. 6) | Original locked; creator issues Adjustment (±Δ) → effective immediately, disputable → new obligation/credit | "Asha added an adjustment" | original allocations untouched | adjustment chain | yes | dispute adjustment |
| 7 | Duplicate settlement both record ₹500 (Scen. 7) | Second creation warns (SETTLE-006); if both slip through, second confirmation review shows balance already 0 → confirming would cross zero → explicit warning; reject path | "A similar payment already exists" | at most one applies without explicit override | both attempts logged | dup warning | reject duplicate |
| 8 | Offline create, then blocked before sync (Scen. 8) | Server rejects on sync → Failed | "Couldn't share — you're no longer connected" | Keep-as-personal or discard | rejection logged | none to blocker | F16 |
| 9 | Remove friend owing ₹2000 (Scen. 9) | Removed state; both view history/balance; settlement still possible; no new expenses | "Friend removed — balance remains" | none | removal event | optional notify: none (silent) | re-invite |
| 10 | Multi-currency ₹500 vs $20 (Scen. 10) | Two independent balance rows; two separate settlements | per-currency rows | no conversion | — | — | — |
| 11 | Participant never opens the expense | Nothing required; share stays confirmed and settleable; "New" badge persists until opened | — | fully effective | — | creation push only | dispute remains available until allocation |
| 12 | Settlement rejected | Initiator entry voided w/ audit | "Payment not confirmed" | balance unchanged | yes | reject → initiator | re-record |
| 13 | Cancel a confirmed expense | Allowed pre-allocation; confirmed amounts reversed | "Expense cancelled by Asha" | balances/analytics reverted | yes | yes | — |
| 14 | Concurrent settle from both devices | Server serializes by relationship version; second gets stale-balance error → refreshed review | "Balance changed, review again" | one applies | yes | — | resubmit |
| 15 | Creator deletes account with receivable | Warned; proceeds; counterparty sees "Deleted user", balance frozen-visible | per §17.12 | no erasure of counterparty history | yes | none | support/export |
| 16 | Expense in currency with no smallest-unit rep issue (e.g., JPY) | Rounding in minor units of that currency | — | — | — | — | — |
| 17 | Settle amount > net (cross zero) | Allowed with explicit warning; credit allocation flips direction | "This will flip who owes whom" | credit recorded | yes | yes | reverse (mutual) |
| 18 | Harassing text in title/note | Report via block flow; blocked content hidden | report categories | none | report stored | none | support review |

---

## 19. Permissions matrix

| Action | Creator/Payer | Participant | Settlement sender | Settlement receiver | Removed friend | Blocked user | Backend (CF) |
|---|---|---|---|---|---|---|---|
| View expense | ✔ | ✔ (own share focus) | ✔ | ✔ | ✔ history | ✔ history | ✔ |
| Edit expense | ✔ pre-allocation | ✖ (own tag only) | ✖ | ✖ | ✖ | ✖ | system fixes w/ audit |
| Cancel expense | ✔ pre-allocation | ✖ | ✖ | ✖ | ✖ | ✖ | ✔ (support, audited) |
| Dispute / withdraw dispute | ✖ | ✔ own share | — | — | ✔ existing items | ✖ | ✖ |
| Create expense with X | needs Connected | — | — | — | ✖ | ✖ | validates |
| Initiate settlement | ✔ | ✔ | ✔ | ✔ | ✔ | ✖ | ✖ |
| Confirm/reject settlement | — | — | ✖ own | ✔ / (flip) | ✔ | ✖ | ✖ |
| Reverse settlement | mutual | mutual | request | confirm | mutual | ✖ | ✔ support |
| Export own records | ✔ | ✔ | ✔ | ✔ | ✔ | ✔ | — |
| Delete relationship data | ✖ (cancel/adjust only) | ✖ | ✖ | ✖ | ✖ | ✖ | retention jobs only |

---

## 20. Notification matrix

Channels: in-app (always), push (preference, default on), email (only invitation-to-unregistered + account-lifecycle). Lock-screen: generic copy unless "Show details" ON. Dedup key: (event type, object id, recipient); edits collapse.

| Event | Recipient | Push copy intent (detailed / generic) | Deep link | Sensitivity | Pref control |
|---|---|---|---|---|---|
| Friend request received | invitee | "Asha wants to connect" / "New friend request" | request detail | name | master toggle |
| Request accepted | inviter | "Rohan accepted" / "Request update" | friend detail | name | master |
| Request declined | — none (silent) | — | — | — | — |
| Expense added | each participant | "Asha added Dinner — your share ₹333" / "New shared expense" | expense (participant view) | amount+name | per-event, per-friend mute |
| Expense edited | participants | diff summary / "Expense updated" | expense | amount | same |
| Expense disputed | creator | "Rohan flagged Dinner" / "Expense needs review" | expense | name | same |
| Expense cancelled | participants | "Dinner was cancelled" / "Expense update" | expense | — | same |
| Settlement recorded | counterparty | "Rohan recorded ₹500 payment" / "Payment to confirm" | settlement confirm | amount | same |
| Settlement confirmed | initiator | "Asha confirmed ₹500" / "Payment confirmed" | settlement detail | amount | same |
| Settlement rejected | initiator | "Payment not confirmed" | settlement detail | — | same |

---

## 21. Data and backend implications

Conceptual entities (Firestore-friendly, not a schema):
- **Connection** {userA, userB, state, createdAt, stateHistory} — canonical pair doc.
- **Invitation** {senderId, targetEmailHash, state, expiresAt, resendCount}.
- **SharedExpense** {id, creatorId=payerId, total, currency, date, title, splitMethod, version, state} + **ParticipantShare** subrecords {userId, amountMinor, state, personalTagRef(private), stateHistory}.
- **Settlement** {relationshipId, direction, amountMinor, currency, method, initiatorId, state, note} + **Allocation** {settlementId, obligationRef, type: payment|offset|credit, amountMinor} — immutable.
- **RelationshipBalance** (cache) {relationshipId, currency, confirmedNet, disputedTotal, version}.
- **ActivityEvent** (append-only audit) {actor, verb, objectRef, before/after snapshot, ts, opId}.
- **Notification** records per recipient.

Invariants engineering must preserve:
1. Obligation/allocation log is append-only source of truth; RelationshipBalance is a derived cache recomputed transactionally with each write; a scheduled reconciler verifies cache = log.
2. All cross-user mutations (invite, accept, expense create/edit/cancel, share dispute/withdraw, settlement lifecycle) go through **Cloud Functions** with auth checks; Firestore Security Rules deny direct client writes to any document affecting another user. Clients read their own projections.
3. Every mutation carries a client `opId`; functions are idempotent per opId (retry-safe, OFFLINE-004).
4. Settlement confirmation writes settlement state + all allocations + balance update in **one transaction**, guarded by a relationship `version` (optimistic concurrency → edge case 14).
5. Per-user projection docs (my friends, my shares, my balances) so security rules stay simple and reads cheap; real-time listeners on friend detail + activity; overview can be polled/paged.
6. Email lookup for invitations happens only server-side against hashed email; the response never varies by registration status (timing-safe too).
7. Notifications triggered by the same functions that commit state (no client-triggered pushes).
8. Index-heavy queries: shares by (userId, state), settlements by (relationshipId, state), activity by (relationshipId, ts desc). Predefine composite indexes.
9. Retention: reports and audit events retained ≥ per policy; account deletion anonymizes user references in counterparty-visible records rather than deleting them.
10. Existing local DB gains: `settlement` entry type excluded from stats, shared metadata on expenses, personal-share field used by analytics. Migration: purely additive; old app versions ignore new fields — but see §24 for version gating.

---

## 22. Non-functional requirements

- **Security:** server-authoritative shared writes; rules tested with the Firebase emulator rules suite; no client can read another user's accounts, tags, or unrelated expenses.
- **Privacy:** enumeration-proof invitations (FRIEND-002); lock-screen defaults (NOTIF-001); analytics hygiene (PRIVACY-001); data export includes shared records.
- **Accessibility:** WCAG AA; status never color-only; screen-reader money phrasing with direction.
- **Performance:** friend overview interactive <1s on cached data; settlement confirm round-trip <3s p95; split builder recalcs locally at 60fps.
- **Scalability:** design for 100s of friends, 10k shared expenses per relationship; balance reads O(1) via cache.
- **Reliability/auditability:** append-only events; reconciler job; INV-1..5 asserted in integration tests.
- **Offline:** per §OFFLINE; drafts survive app restarts and sign-out is blocked while unsynced financial drafts exist (warn + explicit discard).
- **Localization:** all copy externalized; currency formatting per locale; minor-unit math per currency (JPY 0-decimal etc.).
- **Firebase efficiency:** projection docs to avoid fan-out reads; listeners scoped to open screens; notification writes batched.

---

## 23. Analytics and success metrics

Events (no amounts, titles, emails, names; opaque ids): invite_sent, invite_accepted, friend_removed, friend_blocked, shared_expense_created {participant_count, split_method, currency}, expense_opened {latency_bucket}, share_disputed, dispute_withdrawn, expense_edited {material}, expense_cancelled, settlement_recorded {method, partial|full, initiator_role}, settlement_confirmed {latency_bucket}, settlement_rejected, duplicate_warning_shown {acted}, sync_rejected {reason}.

- **North star:** weekly users with ≥1 confirmed shared expense or settlement.
- **Adoption:** users with ≥1 friend; invites/user; acceptance rate; shared expenses/user/week; split-method mix.
- **Quality:** dispute rate, dispute-resolution time, median time-to-open (New badge cleared), time-to-settlement, partial vs full ratio, settlement confirmation rate, duplicate-settlement warning rate, sync failure rate, cache/log reconciliation mismatches (target 0).
- **Guardrails:** overall retention of non-adopters (feature must not degrade core), notification opt-out rate, support tickets tagged shared-expenses.
- **Safety:** blocks per 1k users, reports by category, invite rate-limit hits.

---

## 24. Rollout plan

1. **Emulator-first:** full rules + functions suite in Firebase emulator; property tests for split/rounding/allocation determinism.
2. **Internal dogfood** behind a server-side feature flag (Remote Config), team accounts only.
3. **Closed beta** (invite-gated flag): both parties must be flagged; expense creation to unflagged users blocked server-side with friendly error.
4. **Version gating:** shared APIs require a minimum app version; older clients never see shared entities (server filters projections), so no crash-on-unknown-type. Local DB migration is additive.
5. **Backward compatibility:** a user on an old version who is invited sees nothing until upgrade; invitation email/push says "update required".
6. **Push rollout:** new FCM topics/channels registered at upgrade; notification preferences default-safe.
7. **Monitoring:** function error rates, reconciliation mismatch alarm (P0), settlement confirmation latency, security-rules denial spikes.
8. **Rollback:** flag off halts new shared writes; existing data remains readable (read paths stay on); no destructive rollback ever.

---

## 25. Acceptance criteria (Given/When/Then, representative set)

- AC-01 Given B has no account, When A invites b@x.com, Then A sees the identical "Invitation sent" state as for a registered email and B receives one email.
- AC-02 Given A and B are Connected, When A creates ₹130 shared (A ₹100/B ₹30) from HDFC, Then A's HDFC −₹130, A's monthly spending +₹100, both balances show confirmed "B owes A ₹30", B's analytics +₹30 dated to the expense date, B is notified, and net worth updates per setting — with no action required from B.
- AC-03 When B disputes the share, Then B's analytics revert, the ₹30 leaves both settleable balances and net worth, A is notified; When B withdraws the dispute, everything is restored.
- AC-04 When B settles ₹30 via UPI from his bank and A confirms into her bank, Then B bank −₹30, A bank +₹30, no income/expense entries exist, obligation Settled, balance ₹0.
- AC-05 Given ₹100 equal among 3, Then shares are 33.33/33.33/33.34(payer) and UI disclosed the rounding pre-save.
- AC-06 Given exact split rows summing to ≠ total, Then Save is disabled client-side And server rejects if forced.
- AC-07 Given B's confirmed ₹250 share of ₹500, When A edits total to ₹700, Then B's share recomputes to ₹350 in place (balance, analytics, net worth) and B receives a diff notification with dispute available.
- AC-08 Given a settled expense, When A attempts edit, Then only the Adjustment flow is offered; the delta takes effect immediately, B can dispute it, and original allocations remain unchanged.
- AC-09 Given B recorded ₹500 pending settlement, When A starts "Record payment received" ₹500 same direction, Then a duplicate warning with link is shown.
- AC-10 Given both users confirm settlements concurrently, Then exactly one transaction commits and the other receives a stale-balance error and refreshed review.
- AC-11 Given A owes B ₹800 and B owes A ₹300, When A settles ₹500, Then offsets of ₹300 and payment of ₹500 are allocated oldest-first and all underlying items read Settled.
- AC-12 Given B removes A with ₹2000 open, Then both still see history and balance, B can still settle, neither can create new shared expenses.
- AC-13 Given B blocked A, When A's offline draft with B syncs, Then server rejects, A sees Failed with Keep-as-personal (full amount default) and no notification reaches B.
- AC-14 Given balances ₹500 and $20 exist, Then they display as separate rows and a settlement screen never mixes currencies.
- AC-15 Given a retried settlement submit with the same opId, Then exactly one settlement exists.
- AC-16 Given lock-screen details OFF, Then no push shows names or amounts on the lock screen.

---

## 26. QA scenario inventory

**P0 financial correctness:** AC-02..05, AC-08, AC-11, AC-15; reconciliation cache=log after randomized action sequences (property test); settlement excluded from every statistic (monthly, category, cash flow, savings rate, largest, exports); rounding across currencies incl. 0-decimal; cross-zero settlements; adjustment math.
**P0 security/privacy:** enumeration probes (registered vs not — identical responses/timing); rules deny cross-user writes/reads; blocked-user interaction attempts; lock-screen payloads; analytics payload audit; deleted-account anonymization.
**P1 primary UX:** invite→accept→create→settle happy path both platforms; all three split methods; dispute + resolve via edit; partial settle; remove/block flows.
**P1 sync:** offline draft → sync; sync rejection paths; concurrent edits/settlements; opId retry storms; listener staleness on friend detail.
**P1 notifications:** every matrix row; dedup; mute; deep links; preference toggles.
**P2 usability:** empty states, long names/emails, 10-participant splits, large histories (pagination), RTL, dynamic type, dark mode.
**P2 unusual:** expense at 10-participant cap with zero payer share; ratio 999:1; sign-out with unsynced draft; timezone edge on expense dates; JPY/₫ minor units.

---

## 27. Dependencies and risks

| Risk / dependency | Impact | Mitigation |
|---|---|---|
| Cloud Functions become mandatory infra (currently thin backend) | New ops surface, cold starts | Keep function set small; min-instances on settlement path; emulator CI |
| Security-rules complexity | Data leak or lockout | Per-user projection docs keep rules simple; rules unit tests are release-blocking |
| Financial consistency (cache vs log) | Trust-destroying | Transactions + reconciler + P0 alarm |
| Email deliverability for invites | Funnel loss | Reputable sender (Firebase ext/SES); measure invite→signup |
| Identity: email-only accounts, users change emails | Broken invite matching | Match on uid post-signup via invitation claim token in link, not raw email |
| Notification infra (FCM channels, prefs) | Missed confirmations | Reuse existing local-notification prefs pattern; in-app center is source of truth |
| Migration/version skew | Old clients mis-render shared data | Server-side version gating (§24.4) |
| Abuse (spam invites, fake debts) | Harm + support load | Rate limits, consent model, block+report, no auto-confirm |
| Support burden (disputes, duplicates) | Cost | Self-serve audit history; duplicate guard; clear copy |
| Scope creep toward Splitwise parity | R2 slips | Non-goals §4 enforced; roadmap §29 |

---

## 28. Open questions

None. Previously open items resolved by stakeholder (2026-07-29):

1. **Net-worth inclusion:** default ON, with one-time explainer card at upgrade.
2. **Receipts/attachments:** the app has no image-attachment feature (removed in Release 1) and Release 2 keeps it that way — shared expenses carry no attachments (PRIVACY-004).
3. **Placement:** Home summary card + entry under More; promote to a tab only if adoption >20%.
4. **Manual "Remind" button:** not in Release 2; moved to fast-follow.
5. **Consent model (2026-07-29):** switched from per-expense approval to dispute-based consent — shares effective at creation, dispute-to-object (§8.5). Removes the approval queue that would not scale for high-frequency pairs (flatmates).

---

## 29. MVP and future roadmap

**Required R2:** friends + blind invitations, block/report, shared expenses (1 payer, ≤10 friends), equal/exact/ratio splits, dispute-based consent, per-currency net balances, settlement with confirmation + FIFO/offset allocation, adjustments, net-worth lines + toggle, notifications + lock-screen privacy, offline drafts, export, audit history.
**Fast-follow:** per-friend "require my approval" toggle (opt-in review for cautious users), friend nicknames, QR/invite links, manual "Remind" button (throttled 1/72h, mutable), percentage UI sugar.
**Longer term:** groups/trips/households, multiple payers, non-user participants, recurring shared expenses, UPI intents + auto verification, cross-currency settlement with FX, comments, receipt OCR, debt simplification, shared budgets.

---

## 30. Final handoff summary

### For design
- Flows F1–F16 (§12); screens 1–28 (§14) with all listed states; components list (§15).
- Non-negotiable UX principles: direction-in-words, pending≠confirmed treatment, net-first hierarchy, visible rounding, receipt-like settlement review, audit within 2 taps, no color-only status.
- Unresolved visual questions: dispute-banner treatment intensity; how per-currency stacks compress on small screens. (Placement decided: Home card + More entry, §28.)

### For engineering
- Invariants INV-1..5 (§9.2); append-only obligations/allocations; balances are caches with reconciler.
- Server-authoritative via Cloud Functions for every cross-user mutation; Security Rules deny direct cross-user writes; per-user projections.
- Idempotency by client opId on all mutations; settlement confirm is a single guarded transaction (relationship version).
- Enumeration-proof, timing-safe invitation endpoint; invitation claim tokens, not raw-email matching.
- Domain entities §21; additive local-DB migration; server version gating for old clients.
- New `settlement` entry type excluded from all income/expense statistics; analytics read personal-share field.

### For QA
- Highest risk: settlement allocation math (offset+FIFO+cross-zero), dispute exclusion/restore correctness, in-place edit recomputation, duplicate settlements, concurrent confirms, cache/log reconciliation.
- Financial checks: the three-ledger separation on every action (§9.1 table is the oracle); settlements absent from every statistic; rounding determinism.
- Concurrency: opId retries, two-device confirms, block-during-sync.
- Permissions: §19 matrix cell-by-cell against Security Rules.
- Privacy: enumeration probes, lock-screen payloads, analytics payload audits, deleted-user anonymization.

---

## Appendix A — Scenario walkthroughs (Scenarios 1–10)

**S1 (unequal split):** Create: Asha HDFC −₹130; Asha Dining +₹100; both balances immediately show confirmed "Rohan owes Asha ₹30"; Rohan's analytics +₹30 (own tag, dated to expense date); net worth ±30 per setting; Rohan notified, item badged "New" until opened. No approval step. Settle ₹30 UPI: Rohan records (bank −₹30, type settlement) → Asha confirms into her bank (+₹30) → allocation marks the share Settled; balance ₹0; zero income/expense entries anywhere.

**S2 (netting):** After both expenses: Rohan→Asha ₹500 confirmed, Asha→Rohan ₹700 confirmed; net "You owe Rohan ₹200" for Asha. Asha settles ₹200: offset allocations cancel ₹500 vs ₹500 (oldest-first), payment ₹200 clears remaining ₹200 of the ₹700 item. Both items Settled; review screen showed both lines.

**S3 (three-way):** ₹1000 equal: Rohan ₹333.33, Meera ₹333.33, Asha ₹333.34 (rounding to payer, disclosed); all confirmed at creation. Meera disputes → her ₹333.33 excluded from balance/analytics/net worth, dispute banner for Asha; Rohan's share unaffected; Asha's analytics remain ₹333.34; balances independent per pair.

**S4 (partial):** ₹1000 owed across items; Rohan pays ₹400 → FIFO: oldest item(s) Settled up to ₹400, next PartiallySettled; balance ₹600; each item shows its allocation history.

**S5 (edit after creation):** share recomputes 250→350 in place, stays confirmed; Rohan's balance/analytics update immediately; diff notification; dispute available if he disagrees.

**S6 (edit after settlement):** original locked; Asha issues Adjustment +Δ; new obligation effective immediately, Rohan notified and may dispute; original allocations untouched; expense reads "Settled · Adjusted".

**S7 (duplicate):** second recording triggers duplicate warning with link; if both pend, the later confirmation review shows balance already cleared and a cross-zero warning; correct path is Reject on the duplicate; all attempts audited.

**S8 (offline + block):** draft syncs → server sees Blocked → reject; Asha gets Failed state with Keep-as-personal (default full ₹ amount, since her cash truly moved) or Discard; Rohan never notified.

**S9 (remove with debt):** relationship Removed; both retain history + ₹2000 balance; settle/confirm still work; new expenses blocked; re-invite possible.

**S10 (multi-currency):** two rows — "Rohan owes you ₹500" and "You owe Rohan $20"; each settles in its own currency; no netting across them.
