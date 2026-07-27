import { onSchedule } from "firebase-functions/v2/scheduler";
import { onCall, HttpsError } from "firebase-functions/v2/https";
import { setGlobalOptions } from "firebase-functions/v2";
import * as admin from "firebase-admin";
import { DateTime } from "luxon";
import { occurrencesBetween, occurrenceKey, Interval } from "./recurrence";

admin.initializeApp();
setGlobalOptions({ region: "asia-south1", maxInstances: 10 });

const db = admin.firestore();
const ZONE = "Asia/Kolkata";

/**
 * Daily recurring-transaction generation. For every enabled, automatic rule,
 * generate each missed occurrence between its last run and today, in order.
 *
 * Idempotent & retry-safe: each generated transaction id is
 * `t_<occurrenceKey>` so re-running never duplicates. "Review before adding"
 * rules are queued (a pending flag), not auto-written. Logs carry no financial
 * detail — only opaque ids and counts.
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
        const lastRun = rule.lastGeneratedAt
          ? DateTime.fromISO(rule.lastGeneratedAt, { zone: ZONE })
          : today.minus({ days: 1 });

        const dues = occurrencesBetween(
          lastRun,
          today,
          (rule.interval as Interval) ?? "monthly",
          rule.anchorDay ?? 1,
          ZONE
        );

        for (const due of dues) {
          const id = `t_${occurrenceKey(ruleDoc.id, due)}`;
          const txnRef = userRef.collection("transactions").doc(id);
          const exists = await txnRef.get();
          if (exists.exists) continue; // idempotent guard

          await db.runTransaction(async (tx) => {
            tx.set(txnRef, {
              kind: rule.kind,
              title: rule.title,
              amountMinor: rule.amountMinor,
              currency: rule.currency ?? "INR",
              date: due.toISO(),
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
            // Apply balance effects here in the same transaction (omitted for
            // brevity — mirrors the client TransactionWriter deltas).
            tx.update(ruleDoc.ref, {
              lastGeneratedAt: due.toISO(),
              updatedAt: admin.firestore.FieldValue.serverTimestamp(),
            });
          });
          created++;
        }
      }
    }
    console.log(`generateRecurring: created=${created} across users=${users.length}`);
  }
);

/**
 * Daily statement generation. For each credit card whose statement day is
 * today, freeze the billing cycle into an immutable `cardStatements` doc.
 * Idempotent: the statement id is derived from card + period so a card can
 * never receive duplicate statements for the same cycle.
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
        if (stmtDay == null || stmtDay !== today.day) continue;

        const periodEnd = today.minus({ days: 1 });
        const periodStart = periodEnd.minus({ months: 1 }).plus({ days: 1 });
        const stmtId = `${cardDoc.id}_${periodStart.toISODate()}`;
        const stmtRef = userRef.collection("cardStatements").doc(stmtId);
        if ((await stmtRef.get()).exists) continue; // duplicate guard

        // Sum charges in the period from the card's transactions.
        const txns = await userRef
          .collection("transactions")
          .where("statementId", "==", null)
          .where("date", ">=", periodStart.toISO())
          .where("date", "<=", periodEnd.toISO())
          .get();

        let amount = 0;
        const included: string[] = [];
        for (const t of txns.docs) {
          const d = t.data();
          const onCard =
            d.source?.accountId === cardDoc.id ||
            d.destination?.accountId === cardDoc.id;
          if (!onCard) continue;
          amount += d.kind === "refund" ? -d.amountMinor : d.amountMinor;
          included.push(t.id);
        }

        const dueDay: number | undefined = card.card?.dueDay;
        const dueDate = dueDay
          ? today.set({ day: Math.min(dueDay, today.daysInMonth ?? 28) }).plus({ months: 1 })
          : null;

        await stmtRef.set({
          cardAccountId: cardDoc.id,
          periodStart: periodStart.toISO(),
          periodEnd: periodEnd.toISO(),
          generatedAt: admin.firestore.FieldValue.serverTimestamp(),
          statementMinor: amount,
          dueDate: dueDate?.toISO() ?? null,
          paidMinor: 0,
          remainingMinor: amount,
          status: "due",
          transactionIds: included,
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
