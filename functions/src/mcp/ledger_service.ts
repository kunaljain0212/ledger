import { firestore } from "firebase-admin";
import { derivedFields, Criteria } from "../search";
import { jsonSafe, searchUserTransactions } from "../transaction_search";
import { TransactionInput, validateDirections, validateRange } from "./schemas";
import { LedgerWriter, timestamp, fingerprint } from "./ledger_writer";
import { StatementReconciler } from "./statement_reconciliation";
import { currencyMetadata } from "./currency";

/** Admin SDK bypasses rules: every reference is rooted in the authenticated uid. */
export class LedgerService {
  private readonly user: firestore.DocumentReference;
  private readonly writer: LedgerWriter;
  private readonly statements: StatementReconciler;
  constructor(private readonly db: firestore.Firestore, uid: string) {
    this.user = db.collection("users").doc(uid);
    this.writer = new LedgerWriter(db, uid);
    this.statements = new StatementReconciler(db, uid);
  }

  async context() {
    const user = (await this.user.get()).data();
    return {
      ...currencyMetadata(user?.settings?.currency),
      serverTime: new Date().toISOString(),
      dateSemantics: "Transaction dates are local calendar dates; use the user's timezone for relative dates.",
    };
  }

  async listAccounts() {
    const context = await this.context();
    const accounts = await this.user.collection("accounts").get();
    return Promise.all(accounts.docs.filter(doc => !doc.get("archived")).map(async doc => {
      const data = doc.data();
      const subs = await doc.ref.collection("subAccounts").get();
      const currency = currencyMetadata(data.currency, context.currency);
      return {
        id: doc.id, name: data.name, type: data.type, ...currency,
        subAccounts: subs.docs.filter(sub => !sub.get("archived")).map(sub => ({
          id: sub.id, name: sub.get("name"), ...currencyMetadata(sub.get("currency"), currency.currency),
          currentBalanceMinor: sub.get("currentBalanceMinor"),
        })),
      };
    }));
  }

  async listTags() {
    const tags = await this.user.collection("tags").get();
    return tags.docs.filter(doc => !doc.get("archived")).map(doc => ({ id: doc.id, name: doc.get("name") }));
  }

  async getTransaction(id: string) {
    const doc = await this.user.collection("transactions").doc(id).get();
    if (!doc.exists || doc.get("deleted")) throw new Error("Transaction not found.");
    return this.present(doc.id, doc.data()!, doc.updateTime);
  }

  async reconcileCardStatement(statementId: string) {
    return this.db.runTransaction(tx => this.statements.repair(tx, statementId));
  }

  async search(criteria: Criteria) {
    validateRange(criteria);
    const tags = criteria.q ? await this.listTags() : [];
    const result = await searchUserTransactions(this.db, this.user.id, {
      ...criteria,
      tagIdsAny: tags.filter(tag => String(tag.name).toLowerCase().includes(criteria.q!.trim().toLowerCase())).map(tag => tag.id),
    });
    return {
      ...result,
      rows: result.rows.map(row => this.present(String(row.id), row)),
      aggregates: result.aggregates ? {
        ...result.aggregates,
        largest: result.aggregates.largest.map(row => this.present(String(row.id), row)),
      } : null,
    };
  }

  async insights(criteria: Criteria) {
    const result = await this.search({ ...criteria, limit: 1, cursor: undefined });
    const context = await this.context();
    return {
      currency: context.currency, from: criteria.from, to: criteria.to,
      totals: result.totals, aggregates: result.aggregates,
      exact: result.totals?.exact ?? false,
      scanned: result.scanned,
    };
  }

  /** A deterministic id plus input fingerprint makes creation retries safe, even after deletion. */
  async create(key: string, input: TransactionInput) {
    validateDirections(input);
    const id = `mcp_${fingerprint(key)}`;
    const ref = this.user.collection("transactions").doc(id);
    const requestHash = fingerprint(input);
    await this.db.runTransaction(async tx => {
      const existing = await tx.get(ref);
      if (existing.exists) {
        if (existing.get("mcpRequestHash") !== requestHash) {
          throw new Error("Idempotency key already used with different transaction details.");
        }
        return;
      }
      const resolved = await this.writer.resolve(tx, input);
      const statement = await this.statements.prepare(tx, id, resolved);
      await this.writer.applyBalances(tx, null, resolved);
      tx.create(ref, {
        ...resolved, ...derivedFields(resolved),
        deleted: false, schemaVersion: 1, creationSource: "manual", integrationSource: "mcp",
        recurringRuleId: null, sharedExpenseId: null, personalShareMinor: null, statementId: statement.statementId,
        mcpRequestHash: requestHash, createdAt: timestamp(), updatedAt: timestamp(),
      });
      statement.apply();
    });
    const saved = await ref.get();
    return this.present(id, saved.data()!, saved.updateTime);
  }

  async update(id: string, expectedVersion: string, input: TransactionInput) {
    validateDirections(input);
    const ref = this.user.collection("transactions").doc(id);
    await this.db.runTransaction(async tx => {
      const previous = await tx.get(ref);
      this.assertEditable(previous, expectedVersion);
      const resolved = await this.writer.resolve(tx, input);
      const statement = await this.statements.prepare(tx, id, resolved, previous.data()!);
      await this.writer.applyBalances(tx, previous.data()!, resolved);
      tx.update(ref, { ...resolved, ...derivedFields(resolved), statementId: statement.statementId, updatedAt: timestamp() });
      statement.apply();
    });
    return this.getTransaction(id);
  }

  async delete(id: string, expectedVersion: string) {
    const ref = this.user.collection("transactions").doc(id);
    await this.db.runTransaction(async tx => {
      const previous = await tx.get(ref);
      if (!previous.exists || previous.get("deleted")) return;
      this.assertEditable(previous, expectedVersion);
      const statement = await this.statements.prepare(tx, id, null, previous.data()!);
      await this.writer.applyBalances(tx, previous.data()!, null);
      tx.update(ref, { deleted: true, updatedAt: timestamp() });
      statement.apply();
    });
    return { id, deleted: true };
  }

  private assertEditable(doc: firestore.DocumentSnapshot, expected: string) {
    if (!doc.exists || doc.get("deleted")) throw new Error("Transaction not found.");
    const data = doc.data()!;
    if (data.cardStatementPayment) {
      throw new Error("Statement payments cannot be edited or deleted as ordinary transactions.");
    }
    if (data.sharedExpenseId || data.recurringRuleId ||
        !["expense", "income", "transfer", "refund"].includes(data.kind)) {
      throw new Error("Manage shared expenses, settlements, recurring entries and statement payments in the Ledger app.");
    }
    if (`${doc.updateTime!.seconds}:${doc.updateTime!.nanoseconds}` !== expected) {
      throw new Error("Transaction changed since it was read. Fetch it again before editing or deleting.");
    }
  }

  private present(id: string, data: firestore.DocumentData, version?: firestore.Timestamp): { id: string; [key: string]: unknown } {
    const { mcpRequestHash, searchTokens, accountIds, ...visible } = jsonSafe(data);
    return { ...visible, ...currencyMetadata(data.currency), id, ...(version ? { version: `${version.seconds}:${version.nanoseconds}` } : {}) };
  }
}
