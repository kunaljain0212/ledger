import * as admin from "firebase-admin";
import request from "supertest";
import { createHash, randomUUID } from "crypto";
import { LedgerService } from "./ledger_service";
import { createMcpApp } from "./app";
import { LedgerOAuthProvider } from "./oauth";
import { transactionSchema } from "./schemas";

// Contended Firestore transactions retry with exponential backoff in the emulator.
jest.setTimeout(30000);

// These tests never contact production. Use the documented demo emulator command.
const suite = process.env.FIRESTORE_EMULATOR_HOST ? describe : describe.skip;
suite("MCP with an isolated Firestore emulator", () => {
  const projectId = "demo-ledger-mcp";
  const base = "https://ledger.example";
  let app: admin.app.App;
  let db: admin.firestore.Firestore;
  let uid: string;
  let ledger: LedgerService;
  const firebaseAuth = {
    verifyIdToken: jest.fn(async (token: string) => {
      if (token !== "valid-firebase-token") throw new Error("invalid token");
      return { uid, email_verified: true, firebase: { sign_in_provider: "google.com" } };
    }),
    getUser: jest.fn(async () => ({ disabled: false, tokensValidAfterTime: "2020-01-01T00:00:00Z" })),
  } as unknown as admin.auth.Auth;
  const input = () => transactionSchema.parse({
    kind: "expense", title: "Lunch", amountMinor: 45000, currency: "INR", date: "2026-12-02", timeZone: "Asia/Kolkata",
    source: { accountId: "bank", subAccountId: "savings" }, tagId: "dining",
  });
  const sub = (account = "bank", id = "savings") => db.doc(`users/${uid}/accounts/${account}/subAccounts/${id}`);
  const balance = async (account = "bank", id = "savings") => (await sub(account, id).get()).get("currentBalanceMinor");

  beforeAll(() => {
    app = admin.initializeApp({ projectId }, `mcp-test-${randomUUID()}`);
    db = app.firestore();
  });
  afterAll(async () => { await db.terminate(); await app.delete(); });
  beforeEach(async () => {
    uid = `user-${randomUUID()}`;
    ledger = new LedgerService(db, uid);
    const batch = db.batch();
    batch.set(db.doc(`users/${uid}`), { settings: { currency: "INR" } });
    for (const [id, type] of [["bank", "bank"], ["card", "creditCard"], ["cash", "cash"]]) {
      batch.set(db.doc(`users/${uid}/accounts/${id}`), { name: id, type, currency: "INR", archived: false });
      batch.set(sub(id, "savings"), { name: "Savings", currency: "INR", currentBalanceMinor: 100000, openingBalanceMinor: 100000, archived: false });
    }
    batch.set(db.doc(`users/${uid}/tags/dining`), { name: "Dining", archived: false });
    await batch.commit();
    jest.clearAllMocks();
  });

  test("creation is atomic and concurrent retries apply balances once", async () => {
    const [a, b] = await Promise.all([ledger.create("same-request", input()), ledger.create("same-request", input())]);
    expect(a.id).toBe(b.id);
    expect(await balance()).toBe(55000);
    expect((await db.collection(`users/${uid}/transactions`).get()).size).toBe(1);
    await expect(ledger.create("same-request", { ...input(), amountMinor: 1 })).rejects.toThrow("different");
    expect(await balance()).toBe(55000);
  });

  test("editing moves effects between accounts and stale edits fail", async () => {
    const saved = await ledger.create("edit", input());
    const updated = await ledger.update(saved.id, String(saved.version), { ...input(), amountMinor: 25000, source: { accountId: "card", subAccountId: "savings" } });
    expect(await balance()).toBe(100000);
    expect(await balance("card")).toBe(75000);
    expect(updated.createdAt).toBe(saved.createdAt);
    await expect(ledger.update(saved.id, String(saved.version), input())).rejects.toThrow("changed");
    expect(await balance("card")).toBe(75000);
  });

  test("deleting transfers reads all balances before writing and reverses once", async () => {
    const saved = await ledger.create("transfer", { ...input(), kind: "transfer", amountMinor: 20000, destination: { accountId: "cash", subAccountId: "savings" } });
    expect(await balance()).toBe(80000);
    expect(await balance("cash")).toBe(120000);
    await Promise.all([ledger.delete(saved.id, String(saved.version)), ledger.delete(saved.id, String(saved.version))]);
    expect(await balance()).toBe(100000);
    expect(await balance("cash")).toBe(100000);
    const retry = await ledger.create("transfer", { ...input(), kind: "transfer", amountMinor: 20000, destination: { accountId: "cash", subAccountId: "savings" } });
    expect(retry.deleted).toBe(true);
    expect(await balance()).toBe(100000);
  });

  test("validates currency, tags, ownership, archive state and balance bounds before any write", async () => {
    for (const bad of [
      { ...input(), currency: "USD" }, { ...input(), tagId: "missing" },
      { ...input(), kind: "transfer" as const, destination: { accountId: "card", subAccountId: "savings" } },
      { ...input(), source: { accountId: "other-users-account", subAccountId: "savings" } },
    ]) await expect(ledger.create(randomUUID(), bad)).rejects.toThrow();
    await db.doc(`users/${uid}/accounts/bank`).update({ archived: true });
    await expect(ledger.create("archived", input())).rejects.toThrow("archived");
    expect(await balance()).toBe(100000);
    await db.doc(`users/${uid}/accounts/bank`).update({ archived: false });
    await sub().update({ currentBalanceMinor: -99_999_999_999 });
    await expect(ledger.create("overflow", input())).rejects.toThrow("range");
    expect((await db.collection(`users/${uid}/transactions`).get()).empty).toBe(true);
  });

  test("does not mutate shared or managed transactions", async () => {
    const saved = await ledger.create("shared", input());
    await db.doc(`users/${uid}/transactions/${saved.id}`).update({ sharedExpenseId: "shared-id" });
    await expect(ledger.update(saved.id, String(saved.version), input())).rejects.toThrow("Ledger app");
    await expect(ledger.delete(saved.id, String(saved.version))).rejects.toThrow("Ledger app");
    expect(await balance()).toBe(55000);
  });

  test("search pagination, tag-name matching and Insights use Ledger flow semantics", async () => {
    await ledger.create("expense", input());
    await ledger.create("refund", { ...input(), kind: "refund", amountMinor: 5000, source: null, destination: input().source });
    await ledger.create("income", { ...input(), kind: "income", amountMinor: 100000, source: null, destination: input().source, tagId: null });
    await ledger.create("transfer", { ...input(), kind: "transfer", amountMinor: 10000, destination: { accountId: "cash", subAccountId: "savings" } });
    const first = await ledger.search({ limit: 1 });
    expect(first.rows).toHaveLength(1);
    expect(first.totals).toEqual({ count: 4, spendingMinor: 40000, incomeMinor: 100000, exact: true });
    const second = await ledger.search({ limit: 1, cursor: first.nextCursor! });
    expect(second.rows[0].id).not.toBe(first.rows[0].id);
    expect((await ledger.search({ q: "Dining" })).rows).toHaveLength(3);
    const insights = await ledger.insights({ from: "2026-12-02", to: "2026-12-02" });
    expect(insights.totals).toEqual(first.totals);
    const other = new LedgerService(db, `other-${randomUUID()}`);
    expect((await other.search({})).rows).toHaveLength(0);
    await expect(other.getTransaction(first.rows[0].id)).rejects.toThrow("not found");
  });

  function expressApp() {
    return createMcpApp(db, firebaseAuth, base, { apiKey: "public", appId: "app", authDomain: "demo.firebaseapp.com", projectId });
  }
  async function connect(scopes = "ledger:read ledger:write", allowWrite = true, checkBindings = false) {
    const http = expressApp();
    const registration = await request(http).post("/register").send({ client_name: "Test agent", redirect_uris: ["https://agent.example/callback"], token_endpoint_auth_method: "none" });
    expect(registration.status).toBe(201);
    const clientId = registration.body.client_id;
    const verifier = "a".repeat(64);
    const challenge = createHash("sha256").update(verifier).digest("base64url");
    const authorization = await request(http).get("/authorize").query({ client_id: clientId, redirect_uri: "https://agent.example/callback", response_type: "code", scope: scopes, state: "state-123", code_challenge: challenge, code_challenge_method: "S256", resource: `${base}/mcp` });
    expect(authorization.status).toBe(302);
    expect(authorization.headers["set-cookie"][0]).toMatch(/^__session=/);
    expect(authorization.headers["set-cookie"][0]).toContain("HttpOnly; Secure; SameSite=Lax");
    const cookie = authorization.headers["set-cookie"][0].split(";")[0];
    const requestId = new URL(authorization.headers.location).searchParams.get("request");
    const page = await request(http).get(`/connect?request=${requestId}`).set("Cookie", cookie);
    expect(page.status).toBe(200);
    expect(page.headers["content-security-policy"]).toContain("frame-ancestors 'none'");
    const approval = await request(http).post("/approve").set("Origin", base).set("Cookie", cookie).send({ requestId, idToken: "valid-firebase-token", allowWrite });
    expect(approval.status).toBe(200);
    const redirect = new URL(approval.body.redirect);
    expect(redirect.searchParams.get("state")).toBe("state-123");
    const tokenBody = { client_id: clientId, grant_type: "authorization_code", code: redirect.searchParams.get("code"), redirect_uri: "https://agent.example/callback", code_verifier: verifier, resource: `${base}/mcp` };
    if (checkBindings) {
      for (const override of [
        { code_verifier: "b".repeat(64) }, { client_id: "unknown-client" },
        { redirect_uri: "https://evil.example/callback" },
      ]) expect((await request(http).post("/token").type("form").send({ ...tokenBody, ...override })).status).toBe(400);
    }
    const token = await request(http).post("/token").type("form").send(tokenBody);
    expect(token.status).toBe(200);
    return { http, clientId, token: token.body, tokenBody };
  }

  const rpc = (http: ReturnType<typeof expressApp>, token: string, method: string, params: object = {}) => request(http).post("/mcp")
    .set("Authorization", `Bearer ${token}`).set("Accept", "application/json, text/event-stream")
    .send({ jsonrpc: "2.0", id: 1, method, params });

  test("OAuth discovery, consent, token exchange and MCP tools work across app instances", async () => {
    const { http, token, tokenBody } = await connect();
    const discovery = await request(http).get("/.well-known/oauth-protected-resource/mcp");
    expect(discovery.body.resource).toBe(`${base}/mcp`);
    expect((await request(http).get("/.well-known/oauth-authorization-server")).body.code_challenge_methods_supported).toEqual(["S256"]);
    const initialized = await rpc(expressApp(), token.access_token, "initialize", { protocolVersion: "2025-11-25", capabilities: {}, clientInfo: { name: "test", version: "1" } });
    expect(initialized.body.result.serverInfo.name).toBe("ledger");
    const tools = await rpc(http, token.access_token, "tools/list");
    expect(tools.body.result.tools.map((tool: { name: string }) => tool.name))
      .toEqual(expect.arrayContaining(["create_transaction", "list_card_statements", "record_card_statement_payment", "reconcile_card_statement"]));
    const created = await rpc(http, token.access_token, "tools/call", { name: "create_transaction", arguments: { idempotencyKey: "rpc-create", transaction: input() } });
    expect(created.body.result.isError).not.toBe(true);
    expect(await balance()).toBe(55000);
    expect((await request(http).post("/token").type("form").send(tokenBody)).status).toBe(400);
    const provider = new LedgerOAuthProvider(db, firebaseAuth, new URL(base));
    expect((await provider.verifyAccessToken(token.access_token)).extra?.uid).toBe(uid);
  });

  test("read-only consent hides and rejects writes even when the client requests write scope", async () => {
    const { http, token } = await connect(undefined, false);
    expect(token.scope).toBe("ledger:read");
    const tools = await rpc(http, token.access_token, "tools/list");
    expect(tools.body.result.tools.map((tool: { name: string }) => tool.name)).not.toContain("create_transaction");
    expect(tools.body.result.tools.map((tool: { name: string }) => tool.name)).not.toContain("create_shared_expense");
    expect(tools.body.result.tools.map((tool: { name: string }) => tool.name)).not.toContain("record_card_statement_payment");
    expect(tools.body.result.tools.map((tool: { name: string }) => tool.name)).not.toContain("reconcile_card_statement");
    expect(tools.body.result.tools.map((tool: { name: string }) => tool.name)).toContain("list_card_statements");
    expect(tools.body.result.tools.map((tool: { name: string }) => tool.name)).toContain("list_friends");
    const attempt = await rpc(http, token.access_token, "tools/call", { name: "create_transaction", arguments: { idempotencyKey: "blocked", transaction: input() } });
    expect(attempt.body.result?.isError || attempt.body.error).toBeTruthy();
    const splitAttempt = await rpc(http, token.access_token, "tools/call", { name: "create_shared_expense", arguments: {} });
    expect(splitAttempt.body.result?.isError || splitAttempt.body.error).toBeTruthy();
    const paymentAttempt = await rpc(http, token.access_token, "tools/call", { name: "record_card_statement_payment", arguments: {} });
    expect(paymentAttempt.body.result?.isError || paymentAttempt.body.error).toBeTruthy();
    expect(await balance()).toBe(100000);
  });

  test("a write-enabled client can discover a friend and create an app-compatible split through MCP", async () => {
    const { http, token } = await connect();
    const friendUid = `friend-${randomUUID()}`;
    const connectionId = [uid, friendUid].sort().join("_");
    await db.doc(`connections/${connectionId}`).set({ memberUids: [uid, friendUid], state: "active", profiles: { [friendUid]: { name: "Friend", email: "friend@example.invalid" } } });
    const friends = await rpc(http, token.access_token, "tools/call", { name: "list_friends", arguments: {} });
    expect(friends.body.result.structuredContent.result[0].connectionId).toBe(connectionId);
    const split = await rpc(http, token.access_token, "tools/call", { name: "create_shared_expense", arguments: {
      idempotencyKey: "rpc-split", connectionId, title: "Dinner", totalMinor: 10001, currency: "INR",
      date: "2026-12-02", timeZone: "Asia/Kolkata", payerAccount: { accountId: "bank", subAccountId: "savings" }, split: { method: "equal" },
    } });
    expect(split.body.result.isError).not.toBe(true);
    expect(split.body.result.structuredContent.result.payerTransaction.personalShareMinor).toBe(5001);
    expect(await balance()).toBe(89999);
  });

  test("refresh rotation rejects escalation, revokes on replay and supports explicit revocation", async () => {
    const { http, clientId, token } = await connect("ledger:read", false);
    const refresh = { client_id: clientId, grant_type: "refresh_token", refresh_token: token.refresh_token, resource: `${base}/mcp` };
    expect((await request(http).post("/token").type("form").send({ ...refresh, scope: "ledger:read ledger:write" })).status).toBe(400);
    const next = await request(http).post("/token").type("form").send(refresh);
    expect(next.status).toBe(200);
    expect((await request(http).post("/token").type("form").send(refresh)).status).toBe(400);
    expect((await rpc(http, next.body.access_token, "tools/list")).status).toBe(401);
    const fresh = await connect();
    expect((await request(fresh.http).post("/revoke").type("form").send({ client_id: fresh.clientId, token: fresh.token.refresh_token })).status).toBe(200);
    expect((await rpc(fresh.http, fresh.token.access_token, "tools/list")).status).toBe(401);
  });

  test("rejects missing credentials, forged approval, unsafe redirects and foreign audiences", async () => {
    const http = expressApp();
    const unauthorized = await request(http).post("/mcp").send({});
    expect(unauthorized.status).toBe(401);
    expect(unauthorized.headers["www-authenticate"]).toContain("resource_metadata");
    // MCP clients prioritize challenge scope over metadata: don't accidentally force read-only.
    expect(unauthorized.headers["www-authenticate"]).not.toContain('scope="');
    const metadata = await request(http).get("/.well-known/oauth-protected-resource/mcp");
    expect(metadata.body.scopes_supported).toEqual(["ledger:read", "ledger:write"]);
    expect((await request(http).post("/register").send({ redirect_uris: ["http://evil.example/callback"], token_endpoint_auth_method: "none" })).status).toBe(400);
    expect((await request(http).post("/approve").set("Origin", "https://evil.example").send({})).status).toBe(403);
    expect((await request(http).post("/approve").set("Origin", base).send({ requestId: "a".repeat(43), idToken: "valid-firebase-token", allowWrite: true })).status).toBe(400);
    const { token, clientId } = await connect();
    expect((await request(http).post("/token").type("form").send({ client_id: clientId, grant_type: "refresh_token", refresh_token: token.refresh_token, resource: "https://other.example/mcp" })).status).toBe(400);
  });

  test("authorization codes are bound to PKCE, client and redirect; expired access and disabled users fail", async () => {
    const { http, clientId, token } = await connect(undefined, true, true);
    (firebaseAuth.getUser as jest.Mock).mockResolvedValueOnce({ disabled: true });
    expect((await rpc(http, token.access_token, "tools/list")).status).toBe(401);
    const { hash } = await import("./oauth");
    await db.doc(`_mcpTokens/${hash(token.access_token)}`).update({ expiresAt: 1 });
    expect((await rpc(http, token.access_token, "tools/list")).status).toBe(401);
    const credential = (await db.doc(`_mcpTokens/${hash(token.refresh_token)}`).get()).data()!;
    expect(credential.clientId).toBe(clientId);
  });

  test("Insights identifies incomplete aggregates when the scan ceiling is reached", async () => {
    for (let offset = 0; offset < 2001; offset += 500) {
      const batch = db.batch();
      for (let i = offset; i < Math.min(offset + 500, 2001); i++) {
        batch.set(db.doc(`users/${uid}/transactions/seed-${i}`), {
          kind: "expense", title: "Seed", amountMinor: 1, date: "2026-12-02T00:00:00.000", deleted: false,
        });
      }
      await batch.commit();
    }
    const result = await ledger.insights({ from: "2026-12-02", to: "2026-12-02" });
    expect(result.exact).toBe(false);
    expect(result.scanned).toBe(2000);
    expect(result.totals?.count).toBe(2000);
  });
});
