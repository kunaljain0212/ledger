import { onSchedule } from "firebase-functions/v2/scheduler";
import { onCall, HttpsError } from "firebase-functions/v2/https";
import { setGlobalOptions } from "firebase-functions/v2";
import * as admin from "firebase-admin";
import { DateTime } from "luxon";
import {
  clampToMonth,
  Interval,
  localIso,
  nextOccurrence,
  occurrenceKey,
  plannedOccurrences,
} from "./recurrence";
import {
  balanceDeltas,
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
 * refunds only — bill payments (transfers) and income are never counted.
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
          const delta = statementChargeDelta(d as TxnLike, cardDoc.id);
          if (delta === 0) continue;
          amount += delta;
          included.push(t.id);
        }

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
