import { firestore } from "firebase-admin";
import { derivedFields } from "../search";
import { jsonSafe } from "../transaction_search";
import { LedgerWriter, fingerprint, timestamp } from "./ledger_writer";
import { StatementReconciler } from "./statement_reconciliation";
import { SharedExpenseInput, splitShares } from "./shared_schemas";

interface SharedExpenseResult {
  sharedExpense: {
    id: string;
    creatorId: string;
    shares: ReturnType<typeof splitShares>;
    [key: string]: unknown;
  };
  payerTransaction: {
    id: string;
    version: string;
    amountMinor: number;
    personalShareMinor: number;
    statementId: string | null;
    [key: string]: unknown;
  };
}

/** Mirrors the app's two-person, creator-is-payer shared expense contract. */
export class SharedExpenseService {
  private readonly writer: LedgerWriter;
  private readonly statements: StatementReconciler;
  constructor(private readonly db: firestore.Firestore, private readonly uid: string) {
    this.writer = new LedgerWriter(db, uid);
    this.statements = new StatementReconciler(db, uid);
  }

  private friend(connection: firestore.DocumentData) {
    const members = connection.memberUids;
    if (connection.state !== "active" || !Array.isArray(members) || members.length !== 2 ||
        members.some(uid => typeof uid !== "string" || !uid || uid.includes("/")) ||
        new Set(members).size !== 2 || !members.includes(this.uid)) {
      throw new Error("Choose an active friend from list_friends.");
    }
    return members.find((uid: string) => uid !== this.uid) as string;
  }

  async listFriends() {
    const connections = await this.db.collection("connections").where("memberUids", "array-contains", this.uid).get();
    return connections.docs.filter(doc => doc.get("state") === "active").map(doc => {
      const data = doc.data();
      const uid = this.friend(data);
      const profile = data.profiles?.[uid] ?? {};
      return { connectionId: doc.id, name: profile.name || profile.email || "Friend", email: profile.email ?? null };
    });
  }

  async create(input: SharedExpenseInput): Promise<SharedExpenseResult> {
    const id = `mcp_${fingerprint([this.uid, input.idempotencyKey])}`;
    const sharedRef = this.db.collection("sharedExpenses").doc(id);
    const ledgerRef = this.writer.user.collection("transactions").doc(`t_se_${id}`);
    const requestHash = fingerprint(input);
    await this.db.runTransaction(async tx => {
      const [existing, ledger] = await Promise.all([tx.get(sharedRef), tx.get(ledgerRef)]);
      if (existing.exists || ledger.exists) {
        if (existing.get("creatorId") !== this.uid || ledger.get("mcpRequestHash") !== requestHash) {
          throw new Error("Idempotency key already used with different shared expense details.");
        }
        return;
      }
      const connection = await tx.get(this.db.collection("connections").doc(input.connectionId));
      if (!connection.exists) throw new Error("Choose an active friend from list_friends.");
      const friendUid = this.friend(connection.data()!);
      const shares = splitShares(input.totalMinor, input.split, this.uid, friendUid);
      const ownShare = shares.find(share => share.uid === this.uid)?.amountMinor ?? 0;
      const resolved = await this.writer.resolve(tx, {
        kind: "expense", title: input.title, amountMinor: input.totalMinor, currency: input.currency,
        date: input.date, timeZone: input.timeZone, source: input.payerAccount, destination: null,
        tagId: input.tagId, description: null,
      });
      const statement = await this.statements.prepare(tx, ledgerRef.id, resolved);
      await this.writer.applyBalances(tx, null, resolved);
      tx.create(sharedRef, {
        connectionId: input.connectionId, memberUids: connection.get("memberUids"), creatorId: this.uid,
        title: input.title, currency: input.currency, totalMinor: input.totalMinor, date: resolved.date,
        splitMethod: input.split.method, shares, state: "confirmed", createdAt: timestamp(),
      });
      const payerRow = {
        ...resolved, sharedExpenseId: id, personalShareMinor: ownShare,
        recurringRuleId: null, statementId: statement.statementId,
        deleted: false, creationSource: "system", integrationSource: "mcp", schemaVersion: 1,
      };
      tx.create(ledgerRef, {
        ...payerRow, ...derivedFields(payerRow), mcpRequestHash: requestHash,
        createdAt: timestamp(), updatedAt: timestamp(),
      });
      statement.apply();
    });
    const [expense, payer] = await Promise.all([sharedRef.get(), ledgerRef.get()]);
    const { mcpRequestHash, searchTokens, accountIds, ...visible } = jsonSafe(payer.data()!);
    return { sharedExpense: { ...jsonSafe(expense.data()!), id }, payerTransaction: {
      ...visible, id: payer.id, version: `${payer.updateTime!.seconds}:${payer.updateTime!.nanoseconds}`,
    } } as SharedExpenseResult;
  }
}
