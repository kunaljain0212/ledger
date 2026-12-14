# Plan — Statement catch-up import

Status: Draft for decision. No code written.

## 1. The problem, restated

When entries fall behind by a few days, catching up takes three manual steps:

1. Open the bank or card statement next to the app.
2. Work out the date up to which the ledger is complete for that account.
3. Copy every later row into the app, one at a time.

Step 2 is guesswork, and it gets harder when a few later entries already exist. If
the ledger has everything up to the 22nd, nothing from the 23rd to the 28th, and
one entry on the 29th, there is no single "last entry" to resume from. Step 3 is
plain data entry, apart from choosing a category and spotting splits.

The feature has two jobs: **find what is missing**, and **make adding it cheap**.
Reading a PDF or screenshot is only the input to those jobs. Most of the value
is in the matching and the review screen.

## 2. Is it worth it, or is there something simpler?

Ordered from cheapest to most expensive:

| Option | Covers | Verdict |
|---|---|---|
| **A. "Complete through" marker per account.** Show "Last entry: 22 Oct" and a user-set "Verified through" date on the account screen. | Step 2 only | Build it anyway. It takes about an hour and the import reuses it as its starting point. |
| **B. Pasted text or bank CSV/XLS export.** Most Indian netbanking sites export XLS or CSV. Some bank apps also let you copy text. | Steps 2 and 3, with no OCR and no password | Cheapest reliable input. The core is built against this first. |
| **C. PDF statement (often password-protected).** | Steps 2 and 3 | Second input. A password prompt plus text extraction, described below. |
| **D. Screenshots of the bank app's recent transactions.** | Steps 2 and 3, including the last few days | Third input. Least reliable, but it matters most for short gaps (see below). |
| SMS auto-capture | Prevents the backlog | Ruled out. iOS gives apps no SMS access, and the app is sideloaded. |
| Account Aggregator (Sahamati) | Structured, consented bank data | Ruled out. The app would have to register with RBI as a Financial Information User (FIU). Not realistic for a personal app. |

**Important limit on PDFs:** credit-card PDF statements arrive once a month.
For a 5-day gap in the middle of a billing cycle, there is no PDF. The input will
be a screenshot of the card app's "unbilled" list, or a custom-range bank
statement. So the screenshot path matters more than the PDF path for this use
case. It still comes last because it is the least reliable, and the core must be
proven on clean input first.

**Verdict: worth building.** The matcher and review screen are the core: two
screens, one pure-Dart matcher, and one Cloud Function that copies the existing
voice parser. Each input type can ship on its own after that.

## 3. End-to-end flow

```
Account detail ─▶ "Catch up from statement"
   │
   ├─ 1. Input        paste text │ pick CSV/XLS │ pick PDF (password prompt) │ pick screenshots
   ├─ 2. Extract      on device: unlock PDF / read text / read CSV
   ├─ 3. Structure    Cloud Function `parseStatementRows` → [{date, narration, debit, credit, balance?}]
   ├─ 4. Validate     running-balance chain check, de-duplicate overlapping screenshots
   ├─ 5. Match        on device, against ledger txns for this account (§5)
   ├─ 6. Review       missing rows pre-filled; matched rows greyed (§6)
   ├─ 7. Create       bulk write, idempotent ids, one import batch id (§7)
   └─ 8. Reconcile    statement closing balance vs ledger balance → existing reconcile flow (§8)
```

The flow always starts from an account. A statement belongs to exactly one
account, so making the user pick the account first removes guessing about
which bank the statement came from.

## 4. Turning input into rows

### Don't write a parser per bank

Every bank formats statements differently, and banks change their layouts.
Per-bank regex parsers break often and need constant upkeep. The codebase already
has `parseVoiceTransaction`, a deployed OpenAI callable with a strict function
schema (`functions/src/index.ts`). Add a sibling function next to it:

```
parseStatementRows({ text?: string, images?: base64[], accountType })
  → { rows: [{ date: "YYYY-MM-DD", narration, debitMinor, creditMinor, balanceMinor? }],
      openingBalanceMinor?, closingBalanceMinor?, periodStart?, periodEnd? }
```

- It is stateless and reads no Firestore data, like the voice parser.
- It handles text for CSV, pasted text and PDFs, and images for screenshots and
  scanned PDFs, using a vision-capable model.
- The model only structures the rows. **All matching runs on the device in plain
  Dart**, so it is testable and never depends on the model's judgement.
- Cost: a month of statement is a few thousand tokens, so a fraction of a rupee
  per import.

**Privacy:** the statement text includes the account holder's name, the account
number, the address and every counterparty. Before sending, mask account-number
digit runs and the holder name on the device. Add one line to the import screen
saying the text goes to OpenAI, matching how voice capture already discloses it.

### Password-protected PDFs

Indian bank PDFs are usually locked with a password built from details like the
date of birth, the first letters of the name plus the DOB, the customer ID or
part of the PAN. The format differs by bank.

- **Library:** `pdfrx` (built on PDFium, MIT licence) has a `passwordProvider`
  callback that keeps asking until the document opens, and it renders pages to
  images. `syncfusion_flutter_pdf` can also decrypt and extract text, but it
  needs a Syncfusion licence (the free community licence covers individuals).
  Prefer pdfrx. On iOS alone, PDFKit (`unlock(withPassword:)` plus `.string`)
  is a native fallback.
- **UX:** show a password sheet with a per-bank hint ("HDFC: usually your
  customer ID") and an optional "Remember for this account" toggle. The password
  is stored in `flutter_secure_storage`, which the app already uses. The password
  never leaves the device. Unlocking happens locally, and only the extracted text
  is sent.
- **Scanned PDFs with no text layer:** if extraction returns almost no text,
  render the pages to images and use the screenshot path.
- **Step 0 spike, before anything else:** open your real HDFC/ICICI/Axis PDFs
  with pdfrx. Confirm that the text layer exists, that the table's reading order
  survives extraction, and how long a 10-page statement takes on the phone. I
  confirmed the password API exists. I have **not** checked text-extraction
  quality on a real Indian bank statement.

### Screenshots

- Use the system photo picker with multi-select, oldest screen first. Leave out
  the iOS Share Extension for now: it needs an App Group entitlement, which the
  project doesn't have today (the mic widget works through a deep link). Add it
  later if picking photos feels slow.
- Choose between on-device OCR (`google_mlkit_text_recognition`) followed by
  text-only parsing, and sending the image straight to a vision model.
  **Recommendation: vision model.** It reads table layout far better, and the
  image shows nothing that the extracted text wouldn't. The catch: masking can't
  happen before upload.
- **Overlapping screenshots** repeat rows. Merge consecutive screenshots by
  finding the longest run of rows where one image's tail equals the next image's
  head. Don't de-duplicate globally: two ₹20 chai payments on the same day are
  real.
- **Year is missing** from most bank-app lists ("22 Oct"). Use the most recent
  past date with that day and month.
- **Pending or "processing" rows:** show them with a pending badge and leave
  them unselected by default.

### Free correctness check: the running balance

Bank statements include a balance column. For each row, check that
`prev − debit + credit == balance`, allowing ±₹1. Any row that breaks the chain
was misread by the model or OCR. Flag it in red, leave it unselected, and show
the raw narration. This catches the worst kind of error, a wrong amount booked
silently, with no extra machine learning. Card statements usually have no
running balance. For them, compare the sum of rows against the statement's
"total debits" line when one exists.

## 5. Matching: compare the whole window, not one anchor

The "find the last transaction, add everything after it" idea fails on your own
edge case 2: an entry on the 29th would make the matcher skip the 23rd to 28th.
Instead, **match every statement row against the ledger** for the statement's
period. Whatever doesn't match is missing, wherever it falls in time.

```
candidates = ledger txns where (source == account OR destination == account)
             AND date within [periodStart − W, periodEnd + W]
             AND not deleted

for each statement row, closest-amount and closest-date first:
    find an unconsumed candidate with
        same direction (debit ↔ money out of account, credit ↔ money in)
        |amountMinor − rowAmount| ≤ 100 paise          (the ±₹1 rule)
        |date − rowDate| ≤ W                             (W = 1 day bank/UPI, 3 days card)
    if found → MATCHED, consume it (one-to-one)
    else      → MISSING
leftover candidates → "in ledger, not on statement" (shown for information)
```

Details that decide whether this works:

- **One-to-one matching.** Two ₹250 Swiggy orders on one day need two ledger
  entries. One entry must never match twice. Match exact amounts and same-day
  dates first, then widen.
- **Source *or* destination.** Card bill payments and own-account transfers are
  recorded once in the ledger but appear on *both* statements. Refunds and
  `settlement` entries also appear. Checking only `source` would mark all of
  these as missing and duplicate them.
- **Splits match without extra work.** When you paid for a split, the payer
  entry `t_se_<id>` stores the full bill in `amountMinor`. Your share sits in
  `personalShareMinor`. The bank also debited the full bill, so **match on
  `amountMinor`, never on `analyticsMinor`.** Splits where the friend paid have
  no bank row and nothing to match.
- **Date window by account type.** Card transactions can post 1–3 days after
  the purchase. Manually entered dates are also often off by a day.
- **Ambiguous matches.** If a row has several equally good candidates, pick one
  and show a "possible match" badge so the user can check.
- **Where the review starts.** Default to the day after the account's "Verified
  through" date (option A in §2), or to the statement's first day if that date
  isn't set. Unmatched rows before that date go in a collapsed group, "6 older
  rows not in ledger". They are usually small charges you deliberately skipped.
  They stay unselected unless opened.
- **Rows you skipped before.** When the user skips a row, store its fingerprint
  (account, date, amount, normalised narration) in a small
  `importSkips` collection. The next import of an overlapping statement then
  won't offer it again.

The matcher is a pure function, `matchStatement(rows, ledgerTxns, account) →
{matched, missing, ledgerOnly}`, in `lib/domain/`. Give it one test file covering
these cases: the gap-then-later-entry case, a ±₹1 difference, identical
same-day amounts, a transfer seen from both sides, and a split payer entry.

## 6. Review screen

This is the screen used most, so it is designed for speed.

```
┌ HDFC Savings · 22 Oct – 31 Oct ─────────────────┐
│ 14 missing · 9 already in ledger · 1 needs check │
├──────────────────────────────────────────────────┤
│ 23 Oct                                            │
│ ☑ −₹486   Zomato            [Dining ▾]   ⋯       │
│           UPI/ZOMATO/4417…                        │
│ ☑ −₹1,200 Rohan Sharma      [Choose ▾]   Split   │
│ ☐ +₹2,000 Aditi (settle?)   [Income ▾]   ⋯       │
│ 24 Oct                                            │
│ ▪ −₹349   Already in ledger: "Netflix" 24 Oct    │  (greyed, tap to unlink)
│ ⚠ −₹4,8?0 Balance chain broken — check amount    │  (unselected)
├──────────────────────────────────────────────────┤
│            [ Add 12 transactions ]                │
└──────────────────────────────────────────────────┘
```

**Pre-filled for each missing row:**
- **Date and amount** come from the statement. Both can be edited.
- **Kind:** debit becomes expense and credit becomes income. Tap to change it to
  transfer (then pick the other account), refund, or settlement.
- **Title:** the model cleans the narration (`UPI/ZOMATO/4417/…` → "Zomato").
  The raw narration goes into `description`, so it stays searchable.
- **Tag:** the categories are guessable, despite the brief's concern. The voice
  parser's prompt already maps Zomato to Dining and Uber to Transport.
  `parseStatementRows` returns the same `tagId`/`suggestedTagName` fields. On
  the device, **check history first**: if a previous entry with the same
  cleaned title has a tag, use that tag instead of the model's guess. Suggested
  tags show with the existing "suggested" styling, so they read as a proposal.
  Rows with no confident tag are marked **Choose**. The Add button stays
  disabled until every selected row has a tag, which keeps uncategorised
  expenses out of Statistics.

**Row actions** (behind the `⋯` button, or by swiping):
- **Skip.** Not mine, or deliberately not tracked. The skip is remembered (§5).
- **Link to existing.** Pick a ledger entry by hand when the amount differs by
  more than ₹1. This covers one entry recorded for two bank rows, or the reverse.
- **Split** (expenses only). See below.
- **Settlement** (credits only). This replaces "income" when a friend paid you
  back.

**Bulk shortcuts:**
- **Accept all suggested tags.**
- **Select or deselect a whole day.**

### Splits in the review flow

The app already supports turning an expense into a split.
`add_transaction_screen.dart` shows a **Convert** row that opens
`add_shared_expense_screen` with `replaces:` set. When the split is saved, the
original entry is deleted. Two options:

- **v1 (recommended):** a row marked **Split** is still created as a plain
  expense during the bulk save, with a "split pending" badge. Afterwards the app
  opens the existing split builder for each badged row, one after another. This
  reuses the existing screen, keeps the bulk save simple, and handles any
  friend, method or ratio.
- **Later:** an inline split sheet on the review row (friend + equal, exact or
  ratio) that calls `SharedWriter.createSharedExpense` directly with a fixed id.

**Existing bug that blocks v1:** `SharedExpensePrefill` has no date field, and
`add_shared_expense_screen.dart:128` sets `_date = DateTime.now()`. Only the
`editing` path (`:165`) restores a date. As a result, **converting a back-dated
entry to a split today moves it to today's date.** This is a real bug in the
current convert flow, not only in import. Carry the date over from
`replaces.date` before shipping v1. The payer account (`payFrom`) needs the same
check.

## 7. Bulk creation

- **Idempotent ids.** Use `t_imp_<sha1(subAccountId|date|amountMinor|direction|normNarration|n)>`,
  where `n` numbers identical rows within one statement. `TransactionWriter.create`
  already does nothing when the id exists (`transaction_writer.dart:23`). Retrying
  after a network drop, or re-importing the same statement, cannot create
  duplicates. Matching is the main guard against duplicates; the id is the
  backup.
- **`creationSource: CreationSource.import`.** This value is in the enum but
  nothing uses it. Using it marks imported entries for free.
- **`importBatchId`** (new optional field). It enables an **"Undo this import"**
  snackbar and an undo entry in the account's history. Undo deletes the batch
  through the normal `delete` path, so balance changes reverse exactly.
- **One Firestore transaction per row** (`create` runs one `runTransaction`
  each). For around 30 rows this takes a few seconds. Show progress ("Adding
  12/30…"). Because ids are deterministic, a partial failure can be fixed by
  tapping Retry. Don't build a batch writer until this is shown to be slow.
- **Credit-card statements already frozen.** `plannedStatements`
  (`lib/domain/statements.dart:183`) only gathers transactions for statements
  not yet generated. A back-dated card entry that falls inside an
  **already-generated** statement cycle stays outside that frozen snapshot, which
  follows the "statements are immutable" rule. Its amount still changes the
  card's outstanding balance. The review screen should warn about this: "3 rows
  fall in the closed Sep statement; they'll count toward outstanding but not
  that statement's total."

## 8. After the import: reconcile the balance

This is the biggest payoff. It turns "I think I'm caught up" into proof.

- When the statement has a closing balance, compute the ledger balance as of
  `periodEnd`: the current balance minus everything dated after `periodEnd`.
- **If they match within ±₹1:** show "✓ HDFC Savings matches your statement
  through 31 Oct", and move the account's **Verified through** date to
  `periodEnd`.
- **If they differ:** show the difference and open the existing reconcile flow.
  That flow already offers the two required treatments, a correction or real
  income/expense, without picking one silently.

Next time, the import starts from the Verified-through date. That date is the
automatic answer to step 2.

## 9. Edge cases checklist

| Case | Handling |
|---|---|
| Two identical charges on the same day | One-to-one matching. Row number `n` in the id |
| Entry recorded with the wrong amount (off by more than ₹1) | Shows as missing plus a ledger-only entry nearby. "Link to existing" fixes it, and editing the amount is offered |
| One entry recorded for two bank rows, or the reverse | Manual link. Many-to-one matching is out of scope for v1 |
| UPI payment failed and reversed (debit + credit, same amount, close together) | Detect the pair, unselect both, label it "Reversed — skipped" |
| Card bill payment, own-account transfer | Matched through source/destination. If unrecorded, change kind to Transfer and pick the other account. That entry then matches automatically when the other statement is imported |
| Interest credited, bank charges, GST, cashback | Kind and tag suggested (income or expense). Cashback on a card is offered as a refund |
| Foreign-currency card charge plus a separate markup row | Two rows. The user can link the markup to the main entry or add it as Fees |
| Cash withdrawal at an ATM | Suggest a transfer to the Cash account if one exists |
| Statement for the wrong account (user picked HDFC, gave ICICI) | When last-4 or account-number digits are found, compare them with the account. Otherwise, warn when 0% of rows match an account with history |
| Multi-currency account | Statement currency must equal the account currency. Otherwise refuse (no FX in v1) |
| Pending or processing rows in screenshots | Badge them and leave them unselected |
| Archived account | Not offered as a starting point |
| Very large statement (1 year) | Limit the import to 3 months, and tell the user why |
| The model makes up a row | Balance chain catches it on bank statements. On card statements, sum against the statement total. Raw narration always shown |

## 10. Phasing

| Phase | Scope | Rough size |
|---|---|---|
| **0. Spike** | pdfrx on 3 real statements: text layer, reading order, speed. Run 3 real statements through a prototype prompt and check accuracy | 0.5 day |
| **1. Markers** | "Last entry" and "Verified through" on account detail. Fix the date bug in convert-to-split | 0.5 day |
| **2. Core** | `parseStatementRows` callable (text only), `matchStatement` plus its tests, review screen, bulk create with ids and batch undo, balance reconcile hook. Input: paste text / pick CSV | 3–4 days |
| **3. PDF** | pdfrx unlock, password sheet, remembered password, scanned-PDF fallback to images | 1–2 days |
| **4. Screenshots** | Photo picker, vision input, merging overlapping screenshots, year inference, pending rows | 1–2 days |
| Later | Inline split sheet, iOS Share Extension (needs App Group), many-to-one linking | — |

Phase 2 alone already removes most of the manual work. Phases 3 and 4 only add
convenience on top of it.

## 11. Decisions needed from you

1. **Input order:** text/CSV first, as recommended, or screenshots first because
   short gaps in the middle of a cycle are the common case for you?
2. **Privacy:** are you comfortable sending masked statement text and screenshots
   to OpenAI? The alternative is on-device OCR plus a simple text parser, which
   is cheaper but much less accurate.
3. **Split v1:** create as a plain expense and convert straight after (recommended),
   or build the inline split sheet first?
4. **Older unmatched rows:** keep them in a collapsed group, unselected
   (recommended), or never show them?
