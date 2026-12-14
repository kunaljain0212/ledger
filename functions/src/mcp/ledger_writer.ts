import { createHash } from "crypto";
import { firestore } from "firebase-admin";
import { balanceDeltas } from "../statements";
import { MONEY_LIMIT, TransactionInput } from "./schemas";
import { currencyCode } from "./currency";

export const timestamp = () => firestore.FieldValue.serverTimestamp();
export const fingerprint = (value: unknown) => createHash("sha256").update(JSON.stringify(value)).digest("hex");

/** Validates and writes only the authenticated user's private ledger/accounts. */
export class LedgerWriter {
  readonly user: firestore.DocumentReference;
  constructor(private readonly db: firestore.Firestore, uid: string) {
    this.user = db.collection("users").doc(uid);
  }

  async resolve(tx: firestore.Transaction, input: TransactionInput, mode: "ordinary" | "cardPayment" = "ordinary") {
    const user = await tx.get(this.user);
    const ledgerCurrency = currencyCode(user.get("settings.currency"));
    if (ledgerCurrency !== input.currency) {
      throw new Error("Currency must match the ledger currency. Fetch get_ledger_context first.");
    }
    const resolveRef = async (ref: TransactionInput["source"], side: "source" | "destination") => {
      if (!ref) return null;
      const account = this.user.collection("accounts").doc(ref.accountId);
      const parent = await tx.get(account);
      const sub = await tx.get(account.collection("subAccounts").doc(ref.subAccountId));
      if (!parent.exists || !sub.exists || parent.get("archived") || sub.get("archived")) {
        throw new Error("Account or sub-account is missing or archived. Fetch list_accounts again.");
      }
      const accountCurrency = currencyCode(parent.get("currency"), ledgerCurrency);
      if (accountCurrency !== input.currency || currencyCode(sub.get("currency"), accountCurrency) !== input.currency) {
        throw new Error("Account currency must match transaction currency.");
      }
      const type = parent.get("type");
      if (mode === "cardPayment") {
        if (side === "source" && !["bank", "cash", "investment", "otherAsset"].includes(type)) {
          throw new Error("Choose an asset account to pay from.");
        }
        if (side === "destination" && type !== "creditCard") {
          throw new Error("Choose a credit card as the payment destination.");
        }
      } else if (input.kind === "transfer" && side === "destination" && type === "creditCard") {
        throw new Error("Use record_card_statement_payment for a transfer to a credit card.");
      }
      return { ...ref, label: `${parent.get("name")} · ${sub.get("name")}` };
    };
    const source = await resolveRef(input.source, "source");
    const destination = await resolveRef(input.destination, "destination");
    if (input.tagId) {
      const tag = await tx.get(this.user.collection("tags").doc(input.tagId));
      if (!tag.exists || tag.get("archived")) throw new Error("Tag is missing or archived. Fetch list_tags again.");
    }
    return { ...input, date: `${input.date}T00:00:00.000`, source, destination };
  }

  async applyBalances(
    tx: firestore.Transaction, previous: firestore.DocumentData | null, next: firestore.DocumentData | null,
  ) {
    const net = new Map<string, number>();
    for (const [data, sign] of [[previous, -1], [next, 1]] as const) {
      if (!data) continue;
      for (const delta of balanceDeltas(data as Parameters<typeof balanceDeltas>[0])) {
        const path = `accounts/${delta.accountId}/subAccounts/${delta.subAccountId}`;
        net.set(path, (net.get(path) ?? 0) + sign * delta.deltaMinor);
      }
    }
    // Firestore forbids reads after writes, including for two-sided transfers.
    const balances = await Promise.all([...net].map(async ([path, delta]) => {
      const ref = this.db.doc(`${this.user.path}/${path}`);
      const snap = await tx.get(ref);
      if (!snap.exists) throw new Error("An affected sub-account no longer exists.");
      const value = snap.get("currentBalanceMinor") + delta;
      if (!Number.isSafeInteger(value) || Math.abs(value) >= MONEY_LIMIT) throw new Error("Resulting balance is out of range.");
      return { ref, value };
    }));
    for (const { ref, value } of balances) tx.update(ref, { currentBalanceMinor: value, updatedAt: timestamp() });
  }

}
