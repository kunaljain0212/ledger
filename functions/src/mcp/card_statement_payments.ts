import { firestore } from "firebase-admin";
import { z } from "zod";
import { derivedFields } from "../search";
import { currencyMetadata } from "./currency";
import { fingerprint, LedgerWriter, timestamp } from "./ledger_writer";
import { idSchema, MONEY_LIMIT, refSchema, transactionSchema } from "./schemas";

export const listCardStatementsSchema = z.object({ cardAccountId: idSchema }).strict();
export const cardStatementPaymentSchema = transactionSchema.pick({
  amountMinor: true, currency: true, date: true, timeZone: true,
}).extend({
  idempotencyKey: idSchema.describe("Unique payment ID. Reuse it and the same details when retrying."),
  amountMinor: transactionSchema.shape.amountMinor.positive(),
  source: refSchema.describe("Asset account that funded the actual payment."),
  card: refSchema.describe("Credit card account and sub-account that received the payment."),
}).strict();

type Payment = z.infer<typeof cardStatementPaymentSchema>;
type Allocation = { statementId: string; amountMinor: number };

export class CardStatementPayments {
  private readonly writer: LedgerWriter;

  constructor(private readonly db: firestore.Firestore, uid: string) {
    this.writer = new LedgerWriter(db, uid);
  }

  private statements(cardAccountId: string) {
    return this.writer.user.collection("cardStatements").where("cardAccountId", "==", cardAccountId);
  }

  private summary(doc: firestore.QueryDocumentSnapshot) {
    const data = doc.data();
    const paidMinor = data.paidMinor ?? 0;
    return {
      id: doc.id,
      periodStart: data.periodStart,
      periodEnd: data.periodEnd,
      dueDate: data.dueDate ?? null,
      statementMinor: data.statementMinor,
      paidMinor,
      markedPaid: data.markedPaid === true,
      remainingMinor: data.markedPaid ? 0 : Math.max(0, data.statementMinor - paidMinor),
      ...currencyMetadata(data.currency),
    };
  }

  async list(cardAccountId: string) {
    const account = await this.writer.user.collection("accounts").doc(cardAccountId).get();
    if (account.get("type") !== "creditCard" || account.get("archived")) {
      throw new Error("Choose an active credit card returned by list_accounts.");
    }
    const saved = await this.statements(cardAccountId).get();
    return saved.docs.map(doc => this.summary(doc)).sort((a, b) => b.periodEnd.localeCompare(a.periodEnd));
  }

  async record(input: Payment) {
    const { idempotencyKey, card, source, timeZone, currency, date, amountMinor } = input;
    const transactionId = `mcp_card_payment_${fingerprint(idempotencyKey)}`;
    const requestHash = fingerprint({ card, source, timeZone, currency, date, amountMinor });
    const ref = this.writer.user.collection("transactions").doc(transactionId);
    return this.db.runTransaction(async tx => {
      const existing = await tx.get(ref);
      if (existing.exists) {
        if (existing.get("mcpRequestHash") !== requestHash) {
          throw new Error("Idempotency key already used with different payment details.");
        }
        return { transactionId, amountMinor, currency, allocations: existing.get("cardStatementPayment") as Allocation[] };
      }

      const resolved = await this.writer.resolve(tx, {
        kind: "transfer", title: "", amountMinor, currency, date, timeZone,
        source, destination: card, tagId: null, description: null,
      }, "cardPayment");
      const saved = await tx.get(this.statements(card.accountId));
      const outstanding = saved.docs.map(doc => this.summary(doc))
        .filter(statement => statement.remainingMinor > 0)
        .sort((a, b) => a.periodEnd.localeCompare(b.periodEnd) || a.id.localeCompare(b.id));
      if (outstanding.some(statement => statement.currency !== currency)) {
        throw new Error("The credit card has an outstanding statement in another currency.");
      }
      // Match the app: pay oldest first and apply any excess to the newest outstanding statement.
      let remaining = amountMinor;
      const allocations: Allocation[] = [];
      for (const [index, statement] of outstanding.entries()) {
        if (!remaining) break;
        const applied = index === outstanding.length - 1 ? remaining : Math.min(remaining, statement.remainingMinor);
        if (!Number.isSafeInteger(statement.paidMinor + applied) || statement.paidMinor + applied >= MONEY_LIMIT) {
          throw new Error("Resulting statement payment total is out of range.");
        }
        allocations.push({ statementId: statement.id, amountMinor: applied });
        remaining -= applied;
      }

      const cardAccount = await tx.get(this.writer.user.collection("accounts").doc(card.accountId));
      const payment = { ...resolved, title: `${cardAccount.get("name")} bill payment` };
      await this.writer.applyBalances(tx, null, payment);
      tx.create(ref, {
        ...payment, ...derivedFields(payment), cardStatementPayment: allocations,
        deleted: false, schemaVersion: 1, creationSource: "manual", integrationSource: "mcp",
        recurringRuleId: null, sharedExpenseId: null, personalShareMinor: null, statementId: null,
        mcpRequestHash: requestHash, createdAt: timestamp(), updatedAt: timestamp(),
      });
      for (const { statementId, amountMinor: applied } of allocations) {
        tx.update(this.writer.user.collection("cardStatements").doc(statementId), {
          paidMinor: firestore.FieldValue.increment(applied),
          updatedAt: timestamp(),
        });
      }
      return { transactionId, amountMinor, currency, allocations };
    });
  }
}
