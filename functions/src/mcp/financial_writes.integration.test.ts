import * as admin from "firebase-admin";
import { randomUUID } from "crypto";
import { LedgerService } from "./ledger_service";
import { SharedExpenseService } from "./shared_expenses";
import { sharedExpenseSchema } from "./shared_schemas";
import { transactionSchema } from "./schemas";
import { statementChargeDelta, TxnLike } from "../statements";
import { CardStatementPayments, cardStatementPaymentSchema } from "./card_statement_payments";

jest.setTimeout(60000);
const suite = process.env.FIRESTORE_EMULATOR_HOST ? describe : describe.skip;
suite("MCP financial writes with the app closed", () => {
  let app: admin.app.App;
  let db: admin.firestore.Firestore;
  let uid: string;
  let friendUid: string;
  let connectionId: string;
  let ledger: LedgerService;
  let shared: SharedExpenseService;
  let cardPayments: CardStatementPayments;
  const account = (id: string) => ({ accountId: id, subAccountId: "balance" });
  const privateRef = (path: string) => db.doc(`users/${uid}/${path}`);
  const stmtRef = () => privateRef("cardStatements/card_2026-11-15");
  const balance = async (id: string) => (await privateRef(`accounts/${id}/subAccounts/balance`).get()).get("currentBalanceMinor");
  const expense = (amountMinor = 4000, date = "2026-12-14") => transactionSchema.parse({
    kind: "expense", title: "Forgotten purchase", amountMinor, currency: "INR", date, timeZone: "Asia/Kolkata", source: account("card"),
  });
  const split = (overrides: Record<string, unknown> = {}) => sharedExpenseSchema.parse({
    idempotencyKey: "shared", connectionId, title: "Dinner", currency: "INR", totalMinor: 10001,
    date: "2026-12-14", timeZone: "Asia/Kolkata", payerAccount: account("bank"), tagId: "dining",
    split: { method: "equal" }, ...overrides,
  });
  const payment = (overrides: Record<string, unknown> = {}) => cardStatementPaymentSchema.parse({
    idempotencyKey: "bill", source: account("bank"), card: account("card"), amountMinor: 15000,
    currency: "INR", date: "2026-12-20", timeZone: "Asia/Kolkata", ...overrides,
  });
  async function statement(fields: Record<string, unknown> = {}) {
    await stmtRef().set({
      cardAccountId: "card", currency: "INR", periodStart: "2026-11-15T00:00:00.000", periodEnd: "2026-12-14T00:00:00.000",
      dueDate: "2027-01-02T00:00:00.000", openingMinor: 2000, statementMinor: 12000,
      paidMinor: 0, markedPaid: false, transactionIds: ["original"], ...fields,
    });
  }
  beforeAll(() => {
    app = admin.initializeApp({ projectId: "demo-ledger-mcp" }, `financial-test-${randomUUID()}`);
    db = app.firestore();
  });
  afterAll(async () => { await db.terminate(); await app.delete(); });
  beforeEach(async () => {
    uid = `payer-${randomUUID()}`;
    friendUid = `friend-${randomUUID()}`;
    connectionId = [uid, friendUid].sort().join("_");
    ledger = new LedgerService(db, uid);
    shared = new SharedExpenseService(db, uid);
    cardPayments = new CardStatementPayments(db, uid);
    const batch = db.batch();
    batch.set(db.doc(`users/${uid}`), { settings: { currency: "INR" } });
    batch.set(db.doc(`users/${friendUid}`), { sentinel: "friend-private-profile" });
    for (const id of ["bank", "card"]) {
      batch.set(privateRef(`accounts/${id}`), { name: id, type: id === "card" ? "creditCard" : "bank", currency: "INR", archived: false, ...(id === "card" ? { card: { statementDay: 15 } } : {}) });
      batch.set(privateRef(`accounts/${id}/subAccounts/balance`), { name: "Balance", currency: "INR", archived: false, currentBalanceMinor: id === "card" ? -12000 : 500000 });
    }
    batch.set(privateRef("tags/dining"), { name: "Dining", archived: false });
    batch.set(privateRef("transactions/original"), { ...expense(10000, "2026-12-01"), date: "2026-12-01T00:00:00.000", statementId: "card_2026-11-15", deleted: false });
    batch.set(db.doc(`connections/${connectionId}`), {
      memberUids: [uid, friendUid], state: "active", profiles: {
        [uid]: { name: "Payer", email: "payer@example.invalid" },
        [friendUid]: { name: "Friend Fixture", email: "friend@example.invalid" },
      },
    });
    await batch.commit();
  });

  test("card payments post once, allocate oldest first and stay out of spending", async () => {
    await statement();
    const older = privateRef("cardStatements/card_2026-10-15");
    await older.set({
      ...(await stmtRef().get()).data(), periodStart: "2026-10-15", periodEnd: "2026-11-14",
      statementMinor: 5000, paidMinor: 1000,
    });
    const [saved, retry] = await Promise.all([cardPayments.record(payment()), cardPayments.record(payment())]);
    expect(retry).toEqual(saved);
    expect(saved.allocations).toEqual([
      { statementId: older.id, amountMinor: 4000 },
      { statementId: stmtRef().id, amountMinor: 11000 },
    ]);
    expect(await balance("bank")).toBe(485000);
    expect(await balance("card")).toBe(3000);
    const row = await ledger.getTransaction(saved.transactionId);
    expect(row).toMatchObject({ kind: "transfer", amountMinor: 15000, statementId: null });
    expect((await ledger.insights({ from: "2026-12-20", to: "2026-12-20" })).totals?.spendingMinor).toBe(0);
    expect(await cardPayments.list("card")).toMatchObject([
      { id: stmtRef().id, paidMinor: 11000, remainingMinor: 1000 },
      { id: older.id, paidMinor: 5000, remainingMinor: 0 },
    ]);
    await expect(ledger.delete(saved.transactionId, String(row.version))).rejects.toThrow("Statement payments");
    await expect(ledger.update(saved.transactionId, String(row.version), expense())).rejects.toThrow("Statement payments");
    await expect(cardPayments.record(payment({ amountMinor: 20000 }))).rejects.toThrow("different");
    const excess = await cardPayments.record(payment({ idempotencyKey: "excess", amountMinor: 2000 }));
    expect(excess.allocations).toEqual([{ statementId: stmtRef().id, amountMinor: 2000 }]);
    expect((await stmtRef().get()).get("paidMinor")).toBe(13000);
    expect((await cardPayments.record(payment({ idempotencyKey: "advance" }))).allocations).toEqual([]);
    expect((await stmtRef().get()).get("paidMinor")).toBe(13000);
  });

  test("card payment validation rejects invalid accounts without moving balances", async () => {
    await statement();
    await expect(cardPayments.record(payment({ source: account("card") }))).rejects.toThrow("asset account");
    await expect(cardPayments.record(payment({ card: account("bank") }))).rejects.toThrow("credit card");
    await expect(cardPayments.record(payment({ source: account("foreign") }))).rejects.toThrow("missing or archived");
    await expect(ledger.create("bypass", {
      ...expense(), kind: "transfer", source: account("bank"), destination: account("card"),
    })).rejects.toThrow("record_card_statement_payment");
    expect(await balance("bank")).toBe(500000);
    expect(await balance("card")).toBe(-12000);
    expect((await stmtRef().get()).get("paidMinor")).toBe(0);
  });

  test("backdated creates update balances, statement amount and membership exactly once", async () => {
    await statement({ paidMinor: 3000 });
    const [first, retry] = await Promise.all([ledger.create("late", expense()), ledger.create("late", expense())]);
    expect(first.id).toBe(retry.id);
    expect(first.statementId).toBe(stmtRef().id);
    expect(await balance("card")).toBe(-16000);
    const saved = (await stmtRef().get()).data()!;
    expect(saved.statementMinor).toBe(16000);
    expect(saved.paidMinor).toBe(3000);
    expect(saved.openingMinor).toBe(2000);
    expect(saved.dueDate).toBe("2027-01-02T00:00:00.000");
    expect(saved.transactionIds).toEqual(["original", first.id]);
  });

  test("refunds and changes to amount/date keep an unsettled statement consistent", async () => {
    await statement();
    const first = await ledger.create("late", expense());
    const edited = await ledger.update(first.id, String(first.version), expense(6000));
    expect((await stmtRef().get()).get("statementMinor")).toBe(18000);
    const moved = await ledger.update(first.id, String(edited.version), expense(6000, "2026-12-15"));
    expect(moved.statementId).toBeNull();
    expect((await stmtRef().get()).get("statementMinor")).toBe(12000);
    await ledger.delete(first.id, String(moved.version));
    expect(await balance("card")).toBe(-12000);
    const refund = await ledger.create("refund", { ...expense(2000), kind: "refund", source: null, destination: account("card") });
    expect((await stmtRef().get()).get("statementMinor")).toBe(10000);
    await ledger.delete(refund.id, String(refund.version));
    await ledger.delete(refund.id, String(refund.version));
    expect((await stmtRef().get()).get("statementMinor")).toBe(12000);
    expect(await balance("card")).toBe(-12000);
  });

  test.each([{ paidMinor: 12000 }, { paidMinor: 15000 }, { markedPaid: true }])("settled cycles stay closed: %j", async fields => {
    await statement(fields);
    const late = await ledger.create("late", expense());
    expect(late.statementId).toBeNull();
    expect((await stmtRef().get()).get("statementMinor")).toBe(12000);
    const original = await ledger.getTransaction("original");
    await expect(ledger.update("original", String(original.version), expense())).rejects.toThrow("settled");
    await expect(ledger.delete("original", String(original.version))).rejects.toThrow("settled");
    expect(await balance("card")).toBe(-16000);
  });

  test("a zero unpaid cycle accepts its first late purchase and cut-day entries stay outside", async () => {
    await statement({ statementMinor: 0, openingMinor: 0, transactionIds: [] });
    await privateRef("transactions/original").delete();
    await ledger.create("late", expense());
    expect((await stmtRef().get()).get("statementMinor")).toBe(4000);
    const next = await ledger.create("next-cycle", expense(5000, "2026-12-15"));
    expect(next.statementId).toBeNull();
    expect((await stmtRef().get()).get("statementMinor")).toBe(4000);
  });

  test("a touched cycle repairs earlier unassigned MCP rows without reapplying balances", async () => {
    await statement({ paidMinor: 10000 });
    await privateRef("transactions/old-refund").set({ ...expense(4000), kind: "refund", source: null, destination: account("card"), statementId: null, deleted: false });
    await privateRef("transactions/old-purchase").set({ ...expense(5000), statementId: null, deleted: false });
    await ledger.create("late", expense(1000));
    expect((await stmtRef().get()).get("statementMinor")).toBe(14000);
    expect((await stmtRef().get()).get("paidMinor")).toBe(10000);
    expect((await privateRef("transactions/old-refund").get()).get("statementId")).toBe(stmtRef().id);
    expect(await balance("card")).toBe(-13000);
  });

  test("cashback backfill attaches only tagged in-cycle credits without reapplying account effects", async () => {
    await statement({ paidMinor: 3000 });
    await privateRef("tags/rebates").set({ name: "Cashback" });
    const existingCredit = { ...expense(590), kind: "income", source: null,
      destination: account("card"), date: "2026-12-14T11:15:00.000", statementId: null, deleted: false };
    await privateRef("transactions/cashback").set({ ...existingCredit, tagId: "rebates" });
    await privateRef("transactions/unrelated-income").set(existingCredit);
    const repaired = await ledger.reconcileCardStatement(stmtRef().id);
    expect(repaired).toMatchObject({ statementMinor: 11410, paidMinor: 3000, attachedCount: 1 });
    expect(await ledger.reconcileCardStatement(stmtRef().id)).toMatchObject({ statementMinor: 11410, attachedCount: 0 });
    expect(await balance("card")).toBe(-12000);
    expect((await privateRef("transactions/cashback").get()).get("statementId")).toBe(stmtRef().id);
    expect((await privateRef("transactions/unrelated-income").get()).get("statementId")).toBeNull();
    await stmtRef().update({ markedPaid: true });
    await expect(ledger.reconcileCardStatement(stmtRef().id)).rejects.toThrow("settled");
  });

  test("concurrent late purchases cannot lose statement or balance changes", async () => {
    await statement();
    await Promise.all([ledger.create("first", expense()), ledger.create("second", expense(3000))]);
    expect((await stmtRef().get()).get("statementMinor")).toBe(19000);
    expect((await stmtRef().get()).get("transactionIds")).toHaveLength(3);
    expect(await balance("card")).toBe(-19000);
  });

  test("a save racing initial statement generation ends in the same cycle exactly once", async () => {
    await privateRef("transactions/original").update({ statementId: null });
    const [created] = await Promise.all([
      ledger.create("generation-race", expense()),
      db.runTransaction(async tx => {
        if ((await tx.get(stmtRef())).exists) return;
        const rows = await tx.get(db.collection(`users/${uid}/transactions`)
          .where("date", ">=", "2026-11-15").where("date", "<", "2026-12-15"));
        const charges = rows.docs.filter(doc => !doc.get("deleted") && !doc.get("statementId") && statementChargeDelta(doc.data() as TxnLike, "card"));
        tx.create(stmtRef(), {
          cardAccountId: "card", currency: "INR", periodStart: "2026-11-15", periodEnd: "2026-12-14",
          statementMinor: 2000 + charges.reduce((total, doc) => total + statementChargeDelta(doc.data() as TxnLike, "card"), 0),
          openingMinor: 2000, paidMinor: 0, markedPaid: false, transactionIds: charges.map(doc => doc.id),
        });
        for (const doc of charges) tx.update(doc.ref, { statementId: stmtRef().id });
      }),
    ]);
    expect((await stmtRef().get()).get("statementMinor")).toBe(16000);
    expect((await stmtRef().get()).get("transactionIds")).toHaveLength(2);
    expect((await privateRef(`transactions/${created.id}`).get()).get("statementId")).toBe(stmtRef().id);
    expect(await balance("card")).toBe(-16000);
  });

  test("friend discovery is membership scoped and split creation matches app fields/analytics", async () => {
    expect(await shared.listFriends()).toEqual([{ connectionId, name: "Friend Fixture", email: "friend@example.invalid" }]);
    const [created, retry] = await Promise.all([shared.create(split()), shared.create(split())]);
    expect(created.sharedExpense.id).toBe(retry.sharedExpense.id);
    expect(created.sharedExpense.creatorId).toBe(uid);
    expect(created.sharedExpense.shares.map((share: { amountMinor: number }) => share.amountMinor)).toEqual([5001, 5000]);
    expect(created.payerTransaction.personalShareMinor).toBe(5001);
    expect(created.payerTransaction.amountMinor).toBe(10001);
    expect(await balance("bank")).toBe(489999);
    expect((await ledger.insights({ from: "2026-12-14", to: "2026-12-14", split: true })).totals?.spendingMinor).toBe(5001);
    const root = (await db.doc(`sharedExpenses/${created.sharedExpense.id}`).get()).data()!;
    for (const field of ["tagId", "payerAccountLabel", "mcpRequestHash", "payerAccount"]) expect(root[field]).toBeUndefined();
    expect((await db.doc(`users/${friendUid}`).get()).data()).toEqual({ sentinel: "friend-private-profile" });
    expect((await db.collection(`users/${friendUid}/transactions`).get()).empty).toBe(true);
    await expect(shared.create(split({ totalMinor: 20000 }))).rejects.toThrow("different");
  });

  test("split paid on a card bills the full amount while spending counts the own share", async () => {
    await statement({ paidMinor: 3000 });
    const created = await shared.create(split({ payerAccount: account("card"), split: { method: "ratio", selfWeight: 2, friendWeight: 1 } }));
    expect(created.payerTransaction.personalShareMinor).toBe(6668);
    expect(created.payerTransaction.statementId).toBe(stmtRef().id);
    expect((await stmtRef().get()).get("statementMinor")).toBe(22001);
    expect((await stmtRef().get()).get("paidMinor")).toBe(3000);
    expect(await balance("card")).toBe(-22001);
    await expect(ledger.delete(created.payerTransaction.id, String(created.payerTransaction.version))).rejects.toThrow("Ledger app");
  });

  test("exact splits and payer exclusion preserve the shared-expense contract", async () => {
    const exact = await shared.create(split({ split: { method: "exact", selfMinor: 3000, friendMinor: 7001 } }));
    expect(exact.payerTransaction.personalShareMinor).toBe(3000);
    const excluded = await shared.create(split({ idempotencyKey: "excluded", split: { method: "equal", includeSelf: false } }));
    expect(excluded.payerTransaction.personalShareMinor).toBe(0);
    expect(excluded.sharedExpense.shares).toHaveLength(1);
    expect(excluded.sharedExpense.shares[0].uid).toBe(friendUid);
  });

  test("removed/foreign connections, invalid shares and foreign accounts cannot create financial records", async () => {
    const foreign = db.doc(`connections/foreign-${uid}`);
    await foreign.set({ memberUids: [friendUid, "someone-else"], state: "active" });
    for (const input of [
      split({ connectionId: foreign.id }), split({ payerAccount: account("not-my-account") }),
      split({ split: { method: "exact", selfMinor: 1, friendMinor: 1 } }),
      split({ currency: "USD" }), split({ tagId: "missing" }),
    ]) await expect(shared.create(input)).rejects.toThrow();
    await db.doc(`connections/${connectionId}`).update({ state: "removed" });
    expect(await shared.listFriends()).toEqual([]);
    await expect(shared.create(split())).rejects.toThrow("active friend");
    expect(await balance("bank")).toBe(500000);
    expect((await db.collection("sharedExpenses").where("creatorId", "==", uid).get()).empty).toBe(true);
    expect((await ledger.search({ split: true })).rows).toEqual([]);
  });

  test.each([
    { code: "INR", profile: "₹ INR", account: "INR", sub: "INR", bill: "INR" },
    { code: "INR", profile: "INR", account: "₹ INR", sub: "₹ INR", bill: "₹ INR" },
    { code: "INR", profile: "₹ INR", account: "₹ INR", sub: "INR", bill: "₹ INR" },
    { code: "USD", profile: "$ USD", account: "$ USD", sub: "USD", bill: "$ USD" },
  ])("legacy currency labels work for personal/split writes and statements: %j", async labels => {
    await db.doc(`users/${uid}`).update({ "settings.currency": labels.profile });
    for (const id of ["bank", "card"]) {
      await privateRef(`accounts/${id}`).update({ currency: labels.account });
      await privateRef(`accounts/${id}/subAccounts/balance`).update({ currency: labels.sub });
    }
    await privateRef("transactions/original").update({ currency: labels.bill });
    await statement({ currency: labels.bill });
    expect(await ledger.context()).toMatchObject({ currency: labels.code, currencyLabel: labels.profile });
    const accounts = await ledger.listAccounts();
    expect(accounts.every(a => a.currency === labels.code && a.subAccounts.every(sub => sub.currency === labels.code))).toBe(true);
    const saved = await ledger.create("legacy-personal", { ...expense(), currency: labels.code });
    const sharedExpense = await shared.create(split({ currency: labels.code }));
    expect(saved.currency).toBe(labels.code);
    expect(saved.statementId).toBe(stmtRef().id);
    expect(sharedExpense.payerTransaction.currency).toBe(labels.code);
    expect(sharedExpense.sharedExpense.currency).toBe(labels.code);
    expect((await stmtRef().get()).get("statementMinor")).toBe(16000);
    expect(await balance("card")).toBe(-16000);
    expect(await balance("bank")).toBe(489999);
    // Normalize at the boundary, preserving the existing stored display values.
    expect((await db.doc(`users/${uid}`).get()).get("settings.currency")).toBe(labels.profile);
    expect((await privateRef("accounts/card").get()).get("currency")).toBe(labels.account);
    expect((await stmtRef().get()).get("currency")).toBe(labels.bill);
    expect((await ledger.getTransaction("original")).currency).toBe(labels.code);
  });

  test("a real currency mismatch still blocks both write paths atomically", async () => {
    await db.doc(`users/${uid}`).update({ "settings.currency": "₹ INR" });
    await privateRef("accounts/bank").update({ currency: "$ USD" });
    await expect(ledger.create("wrong-ledger", { ...expense(), currency: "USD" })).rejects.toThrow("ledger currency");
    await expect(ledger.create("wrong-account", { ...expense(), source: account("bank") })).rejects.toThrow("Account currency");
    await expect(shared.create(split())).rejects.toThrow("Account currency");
    expect(await balance("bank")).toBe(500000);
    expect((await db.collection("sharedExpenses").where("creatorId", "==", uid).get()).empty).toBe(true);
  });
});
