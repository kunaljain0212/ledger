import { onSchedule } from "firebase-functions/v2/scheduler";
import { onCall, HttpsError } from "firebase-functions/v2/https";
import { onDocumentWritten } from "firebase-functions/v2/firestore";
import { setGlobalOptions } from "firebase-functions/v2";
import { defineBoolean, defineSecret } from "firebase-functions/params";
import * as admin from "firebase-admin";
import OpenAI from "openai";
import { DateTime } from "luxon";
import {
  clampToMonth,
  Interval,
  localIso,
  nextOccurrence,
  occurrenceKey,
  plannedOccurrences,
} from "./recurrence";
import { Criteria, TxnLike as SearchTxn, derivedFields, derivedUnchanged } from "./search";
import { searchUserTransactions } from "./transaction_search";
import {
  balanceDeltas,
  isCashbackTag,
  isStatementCutDay,
  statementChargeDelta,
  statementId,
  statementPeriod,
  TxnLike,
} from "./statements";

admin.initializeApp();
setGlobalOptions({ region: "asia-south1", maxInstances: 10 });

const db = admin.firestore();
const ZONE = "Asia/Kolkata";

export { ledgerMcp } from "./mcp/function";

/**
 * Daily recurring-transaction generation. For every enabled, automatic rule,
 * generate each missed occurrence between its last run and today, in order —
 * using the exact same planner semantics as the client catch-up
 * (lib/data/recurring_catchup.dart): seed fresh rules from their stored
 * `nextOccurrence`, continue generated rules after `lastGeneratedAt`, respect
 * `endDate`, and skip `custom` intervals (no computable schedule).
 *
 * Idempotent & retry-safe: each generated transaction id is
 * `t_<occurrenceKey>` — identical to the client's — and the existence check
 * runs INSIDE the Firestore transaction, so neither retries nor a client
 * generating concurrently can double-apply balance effects. "Review before
 * adding" rules are handled in-app, never auto-written. Logs carry no
 * financial detail — only opaque ids and counts.
 */
export const generateRecurring = onSchedule(
  { schedule: "every day 01:00", timeZone: ZONE },
  async () => {
    const today = DateTime.now().setZone(ZONE).startOf("day");
    const users = await db.collection("users").listDocuments();
    let created = 0;

    for (const userRef of users) {
      const rules = await userRef
        .collection("recurringRules")
        .where("state", "==", "enabled")
        .get();

      for (const ruleDoc of rules.docs) {
        const rule = ruleDoc.data();
        if (rule.mode !== "automatic") continue; // review-required handled in app
        const interval = (rule.interval as Interval) ?? "monthly";
        if (interval === "custom") continue; // no computable schedule — never auto-generate
        const anchorDay: number = rule.anchorDay ?? 1;

        const dues = plannedOccurrences(
          {
            interval,
            anchorDay,
            lastGeneratedAt: rule.lastGeneratedAt ?? null,
            nextOccurrence: rule.nextOccurrence ?? null,
            endDate: rule.endDate ?? null,
          },
          today,
          ZONE
        );

        for (const due of dues) {
          const id = `t_${occurrenceKey(ruleDoc.id, due)}`;
          const txnRef = userRef.collection("transactions").doc(id);
          const next = nextOccurrence(due, interval, anchorDay, ZONE);

          const wrote = await db.runTransaction(async (tx) => {
            // Idempotency guard inside the transaction (matches the client
            // TransactionWriter.create): an existing doc — even a tombstoned
            // one — is never rewritten and its deltas never re-applied.
            if ((await tx.get(txnRef)).exists) return false;

            // Apply balance effects in the same transaction, mirroring the
            // client TransactionWriter sign convention exactly.
            const deltas = balanceDeltas({
              kind: rule.kind,
              amountMinor: rule.amountMinor,
              source: rule.source ?? null,
              destination: rule.destination ?? null,
            });
            const subRefs = deltas.map((d) =>
              userRef
                .collection("accounts")
                .doc(d.accountId)
                .collection("subAccounts")
                .doc(d.subAccountId)
            );
            const subSnaps = await Promise.all(subRefs.map((r) => tx.get(r)));

            tx.set(txnRef, {
              kind: rule.kind,
              title: rule.title,
              amountMinor: rule.amountMinor,
              currency: rule.currency ?? "INR",
              // Offset-less local ISO, exactly what the client writes — the
              // client's date range queries compare these lexicographically.
              date: localIso(due),
              source: rule.source ?? null,
              destination: rule.destination ?? null,
              tagId: rule.tagId ?? null,
              recurringRuleId: ruleDoc.id,
              creationSource: "recurring",
              deleted: false,
              schemaVersion: 1,
              createdAt: admin.firestore.FieldValue.serverTimestamp(),
              updatedAt: admin.firestore.FieldValue.serverTimestamp(),
            });
            deltas.forEach((d, i) => {
              const prev =
                (subSnaps[i].data()?.currentBalanceMinor as number | undefined) ?? 0;
              tx.update(subRefs[i], {
                currentBalanceMinor: prev + d.deltaMinor,
                updatedAt: admin.firestore.FieldValue.serverTimestamp(),
              });
            });
            // Advance the watermark AND the stored next due date, exactly like
            // the client's markGenerated (same offset-less ISO format).
            tx.update(ruleDoc.ref, {
              lastGeneratedAt: localIso(due),
              nextOccurrence: localIso(next),
              updatedAt: admin.firestore.FieldValue.serverTimestamp(),
            });
            return true;
          });
          if (wrote) created++;
        }
      }
    }
    console.log(`generateRecurring: created=${created} across users=${users.length}`);
  }
);

/**
 * Daily statement generation. For each credit card whose statement day is
 * today (month-end aware: day 31 cuts on the 30th of a 30-day month), freeze
 * the billing cycle into an immutable `cardStatements` doc.
 *
 * Idempotent and client-aligned: the statement id is
 * `<cardId>_<isoDate(periodStart)>` with periodStart = the previous month's
 * statement day (clamped), matching lib/domain/statements.dart exactly, so the
 * client catch-up and this function can never double-freeze a cycle. Charge
 * math matches `statementChargeDelta`: card-sourced expenses minus card
 * refunds and tagged cashback credits. Bill payments remain separate.
 */
export const generateStatements = onSchedule(
  { schedule: "every day 02:00", timeZone: ZONE },
  async () => {
    const today = DateTime.now().setZone(ZONE).startOf("day");
    const users = await db.collection("users").listDocuments();
    let created = 0;

    for (const userRef of users) {
      const cards = await userRef
        .collection("accounts")
        .where("type", "==", "creditCard")
        .get();
      if (cards.empty) continue;
      const tags = await userRef.collection("tags").get();
      const cashbackTagIds = new Set(tags.docs.filter(tag => isCashbackTag(tag.get("name"))).map(tag => tag.id));

      for (const cardDoc of cards.docs) {
        const card = cardDoc.data();
        const stmtDay: number | undefined = card.card?.statementDay;
        if (stmtDay == null || stmtDay <= 0 || !isStatementCutDay(today, stmtDay)) {
          continue;
        }

        const { periodStart, periodEnd } = statementPeriod(today, stmtDay);
        const stmtId = statementId(cardDoc.id, periodStart);
        const stmtRef = userRef.collection("cardStatements").doc(stmtId);
        if ((await stmtRef.get()).exists) continue; // duplicate guard

        // Range query in the client's offset-less local ISO date format.
        // Card scoping (source OR destination), tombstones and already-frozen
        // rows are filtered in code — Firestore cannot express the OR, and an
        // equality-on-null filter would silently drop docs missing the field.
        const txns = await userRef
          .collection("transactions")
          .where("date", ">=", localIso(periodStart))
          .where("date", "<", localIso(periodEnd.plus({ days: 1 })))
          .get();

        let amount = 0;
        const included: string[] = [];
        for (const t of txns.docs) {
          const d = t.data();
          if (d.deleted === true) continue;
          if (d.statementId != null) continue; // already frozen into a statement
          const delta = statementChargeDelta(d as TxnLike, cardDoc.id, cashbackTagIds);
          if (delta === 0) continue;
          amount += delta;
          included.push(t.id);
        }

        // DIVERGENCE — this function is undeployed (Spark plan); the client
        // planner in `lib/domain/statements.dart` is the live path and has since
        // gained two rules this block does not have: a card's setup outstanding
        // is folded into its first statement (`openingMinor`), and the due date
        // is the next day-`dueDay` after the cut, which can be the same month.
        // Port both before ever deploying this, or it will freeze wrong amounts.
        const dueDay: number | undefined = card.card?.dueDay;
        const dueDate =
          dueDay != null ? clampToMonth(today.plus({ months: 1 }), dueDay) : null;

        // Field set matches the client's CardStatement.toMap (status is
        // derived by the app, never stored).
        await stmtRef.set({
          cardAccountId: cardDoc.id,
          periodStart: localIso(periodStart),
          periodEnd: localIso(periodEnd),
          generatedAt: admin.firestore.FieldValue.serverTimestamp(),
          statementMinor: amount,
          paidMinor: 0,
          dueDate: dueDate ? localIso(dueDate) : null,
          markedPaid: false,
          transactionIds: included,
          currency: card.currency ?? "INR",
          schemaVersion: 1,
        });
        // Tag the included transactions so later edits are refused by the app.
        const batch = db.batch();
        for (const id of included) {
          batch.update(userRef.collection("transactions").doc(id), { statementId: stmtId });
        }
        await batch.commit();
        created++;
      }
    }
    console.log(`generateStatements: created=${created}`);
  }
);

/**
 * Marks statements overdue when their due date has passed and they are not
 * fully paid. Derived state, run daily so the UI never has to compute it.
 * NOTE: client-written statements never store a `status` field (the app
 * derives status from `markedPaid`/`paidMinor`/`dueDate`), so this only
 * touches legacy docs that carried one.
 */
export const markOverdueStatements = onSchedule(
  { schedule: "every day 03:00", timeZone: ZONE },
  async () => {
    const now = DateTime.now().setZone(ZONE);
    const users = await db.collection("users").listDocuments();
    for (const userRef of users) {
      const due = await userRef
        .collection("cardStatements")
        .where("status", "in", ["due", "partiallyPaid"])
        .get();
      const batch = db.batch();
      for (const s of due.docs) {
        const data = s.data();
        if (!data.dueDate) continue; // missing due date → never overdue
        if (DateTime.fromISO(data.dueDate, { zone: ZONE }) < now) {
          batch.update(s.ref, { status: "overdue" });
        }
      }
      await batch.commit();
    }
  }
);

/**
 * Complete user-data deletion. Callable, requires an authenticated caller
 * deleting their OWN data. Deletes the user's nested Firestore data,
 * retry-safe (recursiveDelete is idempotent).
 */
export const deleteAllUserData = onCall(async (req) => {
  const uid = req.auth?.uid;
  if (!uid) throw new HttpsError("unauthenticated", "Sign-in required.");

  await db.recursiveDelete(db.collection("users").doc(uid));
  return { ok: true };
});

const OPENAI_API_KEY = defineSecret("OPENAI_API_KEY");
// Off until the installed builds can pass attestation (sideloaded/debug-signed
// builds can't); flip with ENFORCE_APP_CHECK=true in functions/.env.<project>.
const ENFORCE_APP_CHECK = defineBoolean("ENFORCE_APP_CHECK", { default: false });

// The parse is billed per call, and anyone can create an account, so cap both
// each user and the whole project per day.
export const VOICE_DAILY_PER_USER = 50;
export const VOICE_DAILY_GLOBAL = 1000;
const MAX_TRANSCRIPT_CHARS = 1000;

/**
 * Counts one voice parse against today's per-user and global limits, or throws
 * resource-exhausted. Counters live in `rateLimits/`, which the security rules
 * leave closed to clients; `expireAt` lets a Firestore TTL policy clear them.
 */
async function consumeVoiceQuota(uid: string): Promise<void> {
  const day = DateTime.now().setZone(ZONE).toISODate();
  const expireAt = admin.firestore.Timestamp.fromMillis(Date.now() + 3 * 864e5);
  const userRef = db.doc(`rateLimits/voice_${day}_${uid}`);
  const globalRef = db.doc(`rateLimits/voice_${day}_global`);
  await db.runTransaction(async (tx) => {
    const [u, g] = await tx.getAll(userRef, globalRef);
    const userCount = (u.get("count") as number | undefined) ?? 0;
    const globalCount = (g.get("count") as number | undefined) ?? 0;
    if (userCount >= VOICE_DAILY_PER_USER || globalCount >= VOICE_DAILY_GLOBAL) {
      throw new HttpsError("resource-exhausted", "Daily voice limit reached.");
    }
    tx.set(userRef, { count: userCount + 1, expireAt });
    tx.set(globalRef, { count: globalCount + 1, expireAt });
  });
}

/**
 * Parse a spoken sentence into a single draft transaction. Callable, requires
 * an authenticated caller. The app supplies its own live accounts + tags so the
 * model resolves ids against exactly what the user has — nothing is stored
 * server-side and no financial data is persisted here; the returned draft only
 * pre-fills the add-transaction form (the user still confirms + saves).
 *
 * Input:  { transcript: string,
 *           accounts: {subAccountId, accountId, label, type}[],
 *           tags: {id, name}[] }
 * Output: the record_transaction function-call arguments (see the schema below).
 */
export const parseVoiceTransaction = onCall(
  { secrets: [OPENAI_API_KEY] },
  async (req) => {
    if (!req.auth?.uid) {
      throw new HttpsError("unauthenticated", "Sign-in required.");
    }
    if (ENFORCE_APP_CHECK.value() && !req.app) {
      throw new HttpsError("failed-precondition", "App verification required.");
    }
    const transcript = String(req.data?.transcript ?? "").trim();
    if (!transcript) {
      throw new HttpsError("invalid-argument", "transcript is required.");
    }
    if (transcript.length > MAX_TRANSCRIPT_CHARS) {
      throw new HttpsError("invalid-argument", "transcript is too long.");
    }
    // Bound the prompt size: the lists are inlined into the model request.
    const list = (v: unknown) => (Array.isArray(v) ? v.slice(0, 200) : []);
    const accounts = list(req.data?.accounts);
    const tags = list(req.data?.tags);
    const connections = list(req.data?.connections);
    await consumeVoiceQuota(req.auth.uid);

    const openai = new OpenAI({ apiKey: OPENAI_API_KEY.value() });
    const resp = await openai.chat.completions.create({
      model: "gpt-4o-mini",
      temperature: 0,
      tool_choice: {
        type: "function",
        function: { name: "record_transaction" },
      },
      tools: [
        {
          type: "function",
          function: {
            name: "record_transaction",
            description:
              "Record the single transaction described by the user's sentence.",
            parameters: {
              type: "object",
              properties: {
                kind: {
                  type: "string",
                  enum: ["expense", "income", "transfer", "refund"],
                  description:
                    "expense unless the sentence clearly says otherwise",
                },
                amountMinor: {
                  type: "integer",
                  description:
                    "amount in minor units (paise): rupees * 100, e.g. 120 rupees = 12000",
                },
                currency: {
                  type: "string",
                  description: "ISO code, default INR",
                },
                tagId: {
                  type: ["string", "null"],
                  description:
                    "id of the best-matching tag from the provided list, or null if none clearly fits",
                },
                suggestedTagName: {
                  type: ["string", "null"],
                  description:
                    "ONLY when tagId is null: a short new category name (1-3 words, Title Case) this transaction should be filed under, e.g. 'Travel', 'Pet Care'. Null whenever tagId is set.",
                },
                subAccountId: {
                  type: ["string", "null"],
                  description:
                    "subAccountId of the account the user named (for a transfer, the SOURCE / from account), or null if not stated / ambiguous",
                },
                toSubAccountId: {
                  type: ["string", "null"],
                  description:
                    "transfer only: the DESTINATION subAccountId money moves TO (subAccountId -> toSubAccountId); null for non-transfers or if not stated",
                },
                title: {
                  type: "string",
                  description: "short human title, e.g. 'Auto ride'",
                },
                note: { type: ["string", "null"] },
                isSplit: {
                  type: "boolean",
                  description:
                    "true if the user wants to split/share this expense with a friend (e.g. 'split dinner with Rohan')",
                },
                connectionId: {
                  type: ["string", "null"],
                  description:
                    "when isSplit, the id of the matching friend connection from the provided connections; null if none clearly matches",
                },
                splitMethod: {
                  type: ["string", "null"],
                  enum: ["equal", "exact", "ratio", null],
                  description: "how to split; default equal",
                },
                payerShareMinor: {
                  type: ["integer", "null"],
                  description:
                    "exact split only: the speaker's own share in paise; null otherwise",
                },
                friendShareMinor: {
                  type: ["integer", "null"],
                  description:
                    "exact split only: the friend's share in paise (payerShareMinor + friendShareMinor = amountMinor); null otherwise",
                },
                splitRatio: {
                  type: ["array", "null"],
                  items: { type: "integer" },
                  description:
                    "ratio split only: [payerParts, friendParts], e.g. [2,1] for a 2:1 split; null otherwise",
                },
                confidence: {
                  type: "number",
                  description: "0..1 overall confidence in this parse",
                },
              },
              required: ["kind", "amountMinor", "title", "confidence"],
            },
          },
        },
      ],
      messages: [
        {
          role: "system",
          content:
            "Convert ONE spoken sentence into ONE transaction for a personal-finance app in India (INR). " +
            "Input is speech-to-text: expect abbreviations, Indian/Hindi-English phrasing, informal bank and merchant names, and minor transcription errors. Interpret INTENT, not exact strings.\n\n" +
            "IDS: tagId, subAccountId and connectionId MUST be an exact id from the arrays below, or null. Never invent, transform, or guess an id. Never put accountId into subAccountId.\n\n" +
            "MATCHING: resolve semantically. 'Axis CC'/'Axis card' -> the Axis credit_card; 'federal account' -> the only Federal account; 'CC'=credit card, 'SA'/'savings', 'CA'/'current'. Account type disambiguates ('Axis savings' vs 'Axis CC'). If ONE record is a clear match, use its id. Only if MULTIPLE plausible records remain and the words can't distinguish them -> null. Do NOT null just because wording differs from the label. If no account is mentioned, subAccountId=null — never default to the first account.\n\n" +
            "TAG = what money was spent ON (purpose), not the payment method. Categories (map to whichever tag actually exists in Tags):\n" +
            "- Transport: auto, rickshaw, Uber, Ola, Rapido, cab, taxi, metro, bus, train, fuel, petrol, diesel, CNG, parking, toll, FASTag\n" +
            "- Groceries: vegetables, fruit, milk, atta, dal, supermarket, Zepto, Blinkit, BigBasket, Instamart, DMart\n" +
            "- Dining: restaurant, cafe, coffee, lunch, dinner, breakfast, Swiggy, Zomato, food delivery, takeaway\n" +
            "- Shopping: clothes, shoes, electronics, gadgets, Amazon/Flipkart/Myntra/Ajio product purchases\n" +
            "- Utilities & Bills: electricity, water, gas, LPG, broadband, wifi, mobile recharge, DTH, cloud (AWS/GCP)\n" +
            "- Rent & Housing: rent, maintenance, society, PG, accommodation\n" +
            "- Healthcare & Grooming: doctor, hospital, medicine, pharmacy, lab test, gym, salon, haircut, spa\n" +
            "- Entertainment: movie, cinema, concert, gaming, Netflix, Prime, Spotify, party\n" +
            "- Gifts: gift/present for someone (a person's name alone does NOT make it a gift or a split)\n" +
            "- AI: ChatGPT, OpenAI, Claude, Gemini, Perplexity, Cursor, Copilot, AI API/subscription\n" +
            "- Salary & Income: salary, paycheck, bonus, freelance/consulting income\n" +
            "- Investments: mutual fund, SIP, stocks, ETF, FD, RD (an 'investment'-type account does NOT force this tag)\n" +
            "- Dharam: temple/religious donation, puja, pandit (never infer from a name)\n" +
            "Merchant follows purpose: 'groceries from Amazon' -> Groceries; 'headphones from Amazon' -> Shopping. Prefer a more specific custom tag when it clearly fits. If nothing fits, tagId=null — don't force one.\n" +
            "NEW TAG: when tagId is null because no existing tag fits, set suggestedTagName to the category this SHOULD be filed under — a durable, reusable spending category, 1-3 words, Title Case ('Travel', 'Pet Care', 'Education'). Never the merchant, the friend, the account or the item itself ('Zomato', 'Rohan', 'Blue Shirt' are wrong). Never a name already present in Tags. Set it to null whenever tagId is set, or when the sentence is too vague to categorise at all.\n\n" +
            "KIND: expense by default; income (salary/received), transfer (move between own accounts), refund. A card payment is an expense, not a transfer. TRANSFER: subAccountId=source (from), toSubAccountId=destination (to); both must be real, distinct accounts.\n\n" +
            "AMOUNT: amountMinor = positive paise (₹120 -> 12000). For a split it's the TOTAL amount, not the user's share. Never negative, never invented.\n\n" +
            "SPLIT: isSplit=true when the cost is shared with, or owed by, a friend: 'split with X', 'share with X', 'between me and X', 'X owes me', 'owed by X', 'I paid for X', 'on X's behalf'. connectionId=matching friend (null if ambiguous). 'dinner with Ketan' or 'gift for Ketan' are NOT splits.\n" +
            "SPLIT SHARES: exact whenever amounts OR percentages per person are stated — convert to paise so payerShareMinor + friendShareMinor = amountMinor exactly; either may be 0. 'I paid 1083, Kunal owes 100%/the whole thing' -> exact, payerShareMinor=0, friendShareMinor=108300. '70% mine' -> exact from the total. 'Kunal owes 400 of the 1000' -> exact 60000/40000. ratio ONLY for bare proportions ('2:1', 'twice as much' -> [2,1]). equal otherwise. payerShare is always the SPEAKER's own share.\n\n" +
            "TITLE: short, what it was for ('Auto ride', 'Dinner', 'ChatGPT'). No account or friend names.\n" +
            "CONFIDENCE 0..1: high when details + id matches are clear (don't lower it for informal wording like 'Axis CC'); lower when something is genuinely ambiguous or missing.\n\n" +
            `Accounts: ${JSON.stringify(accounts)}\n` +
            `Tags: ${JSON.stringify(tags)}\n` +
            `Connections (friends): ${JSON.stringify(connections)}`,
        },
        { role: "user", content: transcript },
      ],
    });

    const call = resp.choices[0]?.message?.tool_calls?.[0];
    if (!call || call.type !== "function") {
      throw new HttpsError("internal", "Model returned no transaction.");
    }
    let parsed: any;
    try {
      parsed = JSON.parse(call.function.arguments);
    } catch {
      throw new HttpsError("internal", "Model returned malformed JSON.");
    }

    // Backstop: the model must only echo ids we supplied. Drop any it
    // invented and cap confidence so the client won't auto-create a
    // transaction built on a hallucinated account/tag/friend.
    const dropUnknownId = (field: string, exists: boolean) => {
      if (parsed[field] != null && !exists) {
        parsed[field] = null;
        parsed.confidence = Math.min(Number(parsed.confidence ?? 0), 0.5);
      }
    };
    dropUnknownId(
      "subAccountId",
      accounts.some((a: any) => a.subAccountId === parsed.subAccountId),
    );
    dropUnknownId(
      "tagId",
      tags.some((t: any) => t.id === parsed.tagId),
    );
    dropUnknownId(
      "connectionId",
      connections.some((c: any) => c.id === parsed.connectionId),
    );
    dropUnknownId(
      "toSubAccountId",
      accounts.some((a: any) => a.subAccountId === parsed.toSubAccountId),
    );

    // Suggested-tag hygiene. A suggestion is only ever an offer to CREATE a
    // category, so: it never coexists with a resolved tagId; if the model
    // "suggested" a name the user already has (including the seeded
    // Uncategorized), resolve it to that tag instead of proposing a duplicate;
    // and anything unusable as a category name is dropped rather than shown.
    {
      const raw = parsed.suggestedTagName;
      const name =
        typeof raw === "string" ? raw.trim().replace(/\s+/g, " ") : "";
      const existing = tags.find(
        (t: any) =>
          typeof t?.name === "string" &&
          t.name.trim().toLowerCase() === name.toLowerCase(),
      );
      // Transfers carry no tag by design, so they never suggest one.
      if (
        !name ||
        name.length > 24 ||
        parsed.tagId != null ||
        parsed.kind === "transfer"
      ) {
        parsed.suggestedTagName = null;
      } else if (existing) {
        parsed.tagId = existing.id;
        parsed.suggestedTagName = null;
      } else {
        parsed.suggestedTagName = name;
      }
    }

    // Transfer invariant: a destination only makes sense for a transfer, and it
    // must differ from the source.
    if (
      parsed.kind !== "transfer" ||
      parsed.toSubAccountId === parsed.subAccountId
    ) {
      parsed.toSubAccountId = null;
    }

    // Split invariants.
    if (!parsed.isSplit) {
      parsed.connectionId = null;
      parsed.splitMethod = null;
    } else if (!parsed.splitMethod) {
      parsed.splitMethod = "equal";
    }
    // Split-number fields only apply to their own method.
    if (parsed.splitMethod !== "exact") {
      parsed.payerShareMinor = null;
      parsed.friendShareMinor = null;
    } else {
      // Repair an exact split the model only half-filled: one side plus the
      // total determines the other. If neither side is usable, or the pair
      // doesn't add up to the total, fall back to review rather than inventing
      // numbers on someone else's ledger.
      const total = Number(parsed.amountMinor);
      const mine = parsed.payerShareMinor;
      const theirs = parsed.friendShareMinor;
      const ok = (v: any) => Number.isInteger(v) && v >= 0 && v <= total;
      if (ok(mine) && !ok(theirs)) {
        parsed.friendShareMinor = total - mine;
      } else if (ok(theirs) && !ok(mine)) {
        parsed.payerShareMinor = total - theirs;
      }
      if (
        !ok(parsed.payerShareMinor) ||
        !ok(parsed.friendShareMinor) ||
        parsed.payerShareMinor + parsed.friendShareMinor !== total
      ) {
        parsed.payerShareMinor = null;
        parsed.friendShareMinor = null;
        parsed.splitMethod = "equal";
        parsed.confidence = Math.min(Number(parsed.confidence ?? 0), 0.5);
      }
    }
    if (parsed.splitMethod !== "ratio" || !Array.isArray(parsed.splitRatio)) {
      parsed.splitRatio = null;
    }

    if (!Number.isInteger(parsed.amountMinor) || parsed.amountMinor <= 0) {
      throw new HttpsError("internal", "Model returned an invalid amount.");
    }
    parsed.confidence = Math.max(0, Math.min(1, Number(parsed.confidence ?? 0)));
    return parsed;
  }
);

// ── Activity search (server-side filter, sort and paging) ──────────────────
//
// Before this, the Activity tab filtered and sorted the *loaded window* of
// transactions — the newest 200, growing on scroll — so "highest amount first"
// meant "highest of what happened to be loaded". These two functions move the
// whole thing onto the database: the client sends criteria, the server ranks and
// filters across every transaction and returns one page plus a cursor.
//
// See `search.ts` for the query plan (one indexable narrowing filter, the full
// criteria re-applied in memory) and why it is shaped that way.

/**
 * Keeps each transaction's derived search fields current: prefix tokens, both
 * account ids in one array, and the boolean flags that stand in for Firestore's
 * unqueryable `!= null` checks.
 *
 * Writes back with `merge` and only the derived fields, so nothing the app owns
 * is touched — and returns early when they already match, which is what stops
 * the write from re-triggering this function forever.
 */
export const indexTransaction = onDocumentWritten(
  "users/{uid}/transactions/{txnId}",
  async (event) => {
    const after = event.data?.after;
    if (!after?.exists) return; // deleted: nothing left to index
    const data = after.data() as SearchTxn;
    const next = derivedFields(data);
    if (derivedUnchanged(data, next)) return;
    await after.ref.set(next, { merge: true });
  }
);

/** App and MCP use the same user-scoped search and aggregate implementation. */
export const searchTransactions = onCall(async (req) => {
  const uid = req.auth?.uid;
  if (!uid) throw new HttpsError("unauthenticated", "Sign-in required.");
  return searchUserTransactions(db, uid, (req.data ?? {}) as Criteria);
});

// Rows written before [indexTransaction] existed carry no derived fields, and a
// trigger cannot reach into the past. That backfill is `src/reindex.ts`, run from
// the CLI (`npm run reindex`) — a migration for an operator, not a button in the
// app, and it covers every user rather than whoever is signed in.
