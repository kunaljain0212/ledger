import { firestore } from "firebase-admin";
import { DateTime } from "luxon";
import { clampToMonth } from "../recurrence";
import { isCashbackTag, statementChargeDelta, TxnLike } from "../statements";
import { MONEY_LIMIT } from "./schemas";
import { currencyCode } from "./currency";

type Row = firestore.DocumentData;
const day = (value: string) => value.slice(0, 10);
const acceptsLateEntries = (statement: Row) => !statement.markedPaid &&
  (!(statement.paidMinor ?? 0) || statement.paidMinor < statement.statementMinor);
const belongs = (statement: Row, row: Row, cashbackTagIds: ReadonlySet<string>) => !row.deleted &&
  currencyCode(row.currency) === currencyCode(statement.currency) &&
  day(row.date) >= day(statement.periodStart) && day(row.date) <= day(statement.periodEnd) &&
  statementChargeDelta(row as TxnLike, statement.cardAccountId, cashbackTagIds) !== 0;

/** Same cycle/settlement rules as the app. All reads precede caller balance writes. */
export class StatementReconciler {
  private readonly user: firestore.DocumentReference;
  constructor(db: firestore.Firestore, uid: string) {
    this.user = db.collection("users").doc(uid);
  }

  private async cashbackTagIds(tx: firestore.Transaction) {
    const tags = await tx.get(this.user.collection("tags"));
    return new Set(tags.docs.filter(tag => isCashbackTag(tag.get("name"))).map(tag => tag.id));
  }

  private async unassignedEntries(
    tx: firestore.Transaction, statement: Row, cashbackTagIds: ReadonlySet<string>, excludedId?: string,
  ) {
    const end = DateTime.fromISO(day(statement.periodEnd), { zone: "UTC" }).plus({ days: 1 }).toISODate()!;
    const pending = await tx.get(this.user.collection("transactions")
      .where("date", ">=", day(statement.periodStart)).where("date", "<", end));
    const members = new Set<string>(statement.transactionIds ?? []);
    const links: firestore.DocumentReference[] = [];
    let contribution = 0;
    for (const doc of pending.docs) {
      const row = doc.data();
      if (doc.id === excludedId || row.statementId != null || !belongs(statement, row, cashbackTagIds)) continue;
      if (!members.has(doc.id)) contribution += statementChargeDelta(row as TxnLike, statement.cardAccountId, cashbackTagIds);
      members.add(doc.id);
      links.push(doc.ref);
    }
    return { members, links, contribution };
  }

  private validateAmount(amount: number) {
    if (!Number.isSafeInteger(amount) || Math.abs(amount) >= MONEY_LIMIT) {
      throw new Error("Resulting statement amount is out of range.");
    }
  }

  async repair(tx: firestore.Transaction, statementId: string) {
    const ref = this.user.collection("cardStatements").doc(statementId);
    const saved = await tx.get(ref);
    if (!saved.exists) throw new Error("Statement not found. Use list_card_statements.");
    const statement = saved.data()!;
    if (!acceptsLateEntries(statement)) throw new Error("A settled statement cannot be changed.");
    const { members, links, contribution } = await this.unassignedEntries(tx, statement, await this.cashbackTagIds(tx));
    const statementMinor = statement.statementMinor + contribution;
    this.validateAmount(statementMinor);
    if (links.length > 0) {
      tx.update(ref, { statementMinor, transactionIds: [...members], updatedAt: firestore.FieldValue.serverTimestamp() });
      for (const link of links) tx.update(link, { statementId, updatedAt: firestore.FieldValue.serverTimestamp() });
    }
    return { statementId, statementMinor, paidMinor: statement.paidMinor ?? 0, attachedCount: links.length };
  }

  async prepare(tx: firestore.Transaction, id: string, next: Row | null, previous: Row | null = null) {
    const collection = this.user.collection("cardStatements");
    const statements = new Map<string, Row>();
    const accountId = next?.kind === "expense" ? next.source?.accountId :
      next?.kind === "refund" || (next?.kind === "income" && next.tagId) ? next.destination?.accountId : undefined;
    const cashbackTagIds = accountId || previous?.statementId ? await this.cashbackTagIds(tx) : new Set<string>();
    if (accountId) {
      const [account, saved] = await Promise.all([
        tx.get(this.user.collection("accounts").doc(accountId)),
        tx.get(collection.where("cardAccountId", "==", accountId)),
      ]);
      for (const doc of saved.docs) {
        if (belongs(doc.data(), next!, cashbackTagIds)) statements.set(doc.id, doc.data());
      }
      const anchor = account.get("card.statementDay");
      if (Number.isInteger(anchor) && anchor >= 1 && anchor <= 31) {
        const date = DateTime.fromISO(day(next!.date), { zone: "UTC" });
        let cut = clampToMonth(date, anchor);
        if (cut <= date) cut = clampToMonth(date.plus({ months: 1 }), anchor);
        const start = clampToMonth(cut.minus({ months: 1 }), anchor);
        const cycleId = `${accountId}_${start.toISODate()}`;
        // Reading even an absent cycle serializes a save against app generation.
        if (!statements.has(cycleId)) {
          const savedCycle = await tx.get(collection.doc(cycleId));
          if (savedCycle.exists) statements.set(cycleId, savedCycle.data()!);
        }
      }
    }
    if (previous?.statementId && !statements.has(previous.statementId)) {
      const saved = await tx.get(collection.doc(previous.statementId));
      if (saved.exists) statements.set(saved.id, saved.data()!);
    }
    const candidates = [...statements].sort(([a], [b]) => {
      if (a === previous?.statementId) return -1;
      if (b === previous?.statementId) return 1;
      return a.localeCompare(b);
    });
    const nextId = next ? candidates.find(([, statement]) =>
      acceptsLateEntries(statement) && belongs(statement, next, cashbackTagIds))?.[0] ?? null : null;
    const updates: { ref: firestore.DocumentReference; amount: number; ids: string[] }[] = [];
    const links = new Map<firestore.DocumentReference, string>();
    for (const [statementId, statement] of statements) {
      const oldIncluded = previous && (previous.statementId === statementId || statement.transactionIds?.includes(id));
      if (oldIncluded && !acceptsLateEntries(statement)) throw new Error("A settled statement cannot be changed.");
      if (!oldIncluded && nextId !== statementId) continue;
      // Repair earlier unassigned entries in this touched cycle, including rows
      // older than the app's paging window. Never apply their account effects again.
      const pending = await this.unassignedEntries(tx, statement, cashbackTagIds, id);
      const { members } = pending;
      for (const ref of pending.links) links.set(ref, statementId);
      // An existing income member was linked as a statement credit. Its old
      // contribution is preserved even if the category was renamed.
      const oldCharge = !oldIncluded ? 0 : previous.kind === "income"
        ? -previous.amountMinor : statementChargeDelta(previous as TxnLike, statement.cardAccountId);
      const newCharge = nextId === statementId ? statementChargeDelta(next as TxnLike, statement.cardAccountId, cashbackTagIds) : 0;
      if (oldIncluded && nextId !== statementId) members.delete(id);
      if (nextId === statementId) members.add(id);
      const amount = statement.statementMinor + pending.contribution - oldCharge + newCharge;
      this.validateAmount(amount);
      updates.push({ ref: collection.doc(statementId), amount, ids: [...members] });
    }
    return {
      statementId: nextId,
      apply: () => {
        for (const update of updates) tx.update(update.ref, {
          statementMinor: update.amount, transactionIds: update.ids,
          updatedAt: firestore.FieldValue.serverTimestamp(),
        });
        for (const [ref, statementId] of links) tx.update(ref, {
          statementId, updatedAt: firestore.FieldValue.serverTimestamp(),
        });
      },
    };
  }
}
