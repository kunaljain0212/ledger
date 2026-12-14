import express, { ErrorRequestHandler } from "express";
import { auth, firestore } from "firebase-admin";
import { z } from "zod";
import { rateLimit } from "express-rate-limit";
import { StreamableHTTPServerTransport } from "@modelcontextprotocol/sdk/server/streamableHttp.js";
import { mcpAuthRouter, getOAuthProtectedResourceMetadataUrl } from "@modelcontextprotocol/sdk/server/auth/router.js";
import { requireBearerAuth } from "@modelcontextprotocol/sdk/server/auth/middleware/bearerAuth.js";
import { LedgerOAuthProvider } from "./oauth";
import { connectPage, FirebaseWebConfig } from "./connect_page";
import { LedgerService } from "./ledger_service";
import { createLedgerMcpServer } from "./server";
import { SharedExpenseService } from "./shared_expenses";
import { CardStatementPayments } from "./card_statement_payments";
import { READ_SCOPE, SCOPES, CONNECTION_COOKIE } from "./schemas";

const requestIdSchema = z.string().regex(/^[A-Za-z0-9_-]{43}$/);
const approvalSchema = z.object({ requestId: requestIdSchema, idToken: z.string().min(1).max(16000), allowWrite: z.boolean() }).strict();
const csrfCookie = (cookie?: string) => {
  const prefix = `${CONNECTION_COOKIE}=`;
  const matches = cookie?.split(";").map(part => part.trim()).filter(part => part.startsWith(prefix)) ?? [];
  return matches.length === 1 ? matches[0].slice(prefix.length) : "";
};

export function createMcpApp(db: firestore.Firestore, firebaseAuth: auth.Auth, publicUrl: string, config: FirebaseWebConfig) {
  const baseUrl = new URL(publicUrl);
  if (baseUrl.protocol !== "https:" || baseUrl.pathname !== "/" || baseUrl.search || baseUrl.hash || baseUrl.username || baseUrl.password) {
    throw new Error("MCP_PUBLIC_URL must be a dedicated HTTPS origin, without a path, query or fragment.");
  }
  const parsedConfig = z.object({ apiKey: z.string().min(1), authDomain: z.string().regex(/^[A-Za-z0-9.-]+$/), projectId: z.string().min(1), appId: z.string().min(1) }).parse(config);
  const provider = new LedgerOAuthProvider(db, firebaseAuth, baseUrl);
  const app = express();
  app.disable("x-powered-by");
  // Firebase's managed proxy supplies one forwarded client hop.
  app.set("trust proxy", 1);
  app.use((_req, res, next) => {
    res.set({ "Cache-Control": "no-store", "Referrer-Policy": "no-referrer", "X-Content-Type-Options": "nosniff", "X-Frame-Options": "DENY" });
    next();
  });
  app.use((req, res, next) => {
    // Cloud Functions may parse JSON before Express sees it; enforce the cap on rawBody too.
    const rawBody = (req as typeof req & { rawBody?: Buffer }).rawBody;
    if (rawBody && rawBody.length > 32 * 1024) {
      res.status(413).json({ error: "request_too_large" });
      return;
    }
    next();
  });
  app.use(express.json({ limit: "32kb" }));
  app.use(mcpAuthRouter({
    provider, issuerUrl: baseUrl, resourceServerUrl: provider.resource,
    scopesSupported: SCOPES, resourceName: "Ledger",
  }));
  app.get("/health", (_req, res) => { res.json({ status: "ok", service: "ledger-mcp" }); });
  app.get("/connect", async (req, res) => {
    try {
      const requestId = requestIdSchema.parse(req.query.request);
      const pending = await provider.connectionRequest(requestId, csrfCookie(req.headers.cookie));
      const page = connectPage(parsedConfig, requestId, pending.clientName, pending.redirectUri, pending.scopes.includes("ledger:write"));
      res.setHeader("Content-Security-Policy", page.csp);
      res.type("html").send(page.html);
    } catch {
      res.status(400).type("text").send("Connection request expired. Start again from your agent.");
    }
  });
  app.post("/approve", rateLimit({ windowMs: 15 * 60 * 1000, limit: 30, standardHeaders: true, legacyHeaders: false }), async (req, res) => {
    if (req.headers.origin !== baseUrl.origin) {
      res.status(403).json({ error: "invalid_origin" });
      return;
    }
    try {
      const data = approvalSchema.parse(req.body);
      const redirect = await provider.approve(data.requestId, csrfCookie(req.headers.cookie), data.idToken, data.allowWrite);
      res.clearCookie(CONNECTION_COOKIE, { secure: true, httpOnly: true, sameSite: "lax", path: "/" });
      res.json({ redirect });
    } catch {
      res.status(400).json({ error: "connection_failed" });
    }
  });
  app.use("/mcp", (req, res, next) => {
    // MCP authenticates only via bearer headers; browser clients receive no cookie credentials.
    res.set({
      "Access-Control-Allow-Origin": "*",
      "Access-Control-Allow-Methods": "POST, OPTIONS",
      "Access-Control-Allow-Headers": "Authorization, Content-Type, Accept, MCP-Protocol-Version, MCP-Session-Id",
      "Access-Control-Expose-Headers": "WWW-Authenticate, MCP-Protocol-Version",
    });
    if (req.method === "OPTIONS") { res.sendStatus(204); return; }
    next();
  });
  app.use("/mcp", requireBearerAuth({
    // Let clients discover both optional scopes from resource metadata on first connection.
    // Advertising only ledger:read in the initial 401 makes compliant clients omit write
    // from their authorization request, hiding the user's optional write consent entirely.
    verifier: provider, expectedResource: provider.resource,
    resourceMetadataUrl: getOAuthProtectedResourceMetadataUrl(provider.resource),
  }));
  app.use("/mcp", (req, res, next) => {
    if (!req.auth?.scopes.includes(READ_SCOPE)) {
      res.setHeader("WWW-Authenticate", `Bearer error="insufficient_scope", scope="${READ_SCOPE}", resource_metadata="${getOAuthProtectedResourceMetadataUrl(provider.resource)}"`);
      res.status(403).json({ error: "insufficient_scope" });
      return;
    }
    next();
  });
  app.post("/mcp", rateLimit({ windowMs: 60 * 1000, limit: 120, standardHeaders: true, legacyHeaders: false }), async (req, res) => {
    const uid = req.auth?.extra?.uid;
    if (typeof uid !== "string") { res.sendStatus(401); return; }
    const server = createLedgerMcpServer(
      new LedgerService(db, uid), req.auth!.scopes, new SharedExpenseService(db, uid), new CardStatementPayments(db, uid),
    );
    // Request-local servers/transports prevent cross-user state leakage and work across instances.
    const transport = new StreamableHTTPServerTransport({ sessionIdGenerator: undefined, enableJsonResponse: true });
    res.on("close", () => { void server.close().catch(() => undefined); });
    try {
      await server.connect(transport);
      await transport.handleRequest(req, res, req.body);
    } catch {
      if (!res.headersSent) res.status(500).json({ error: "request_failed" });
    }
  });
  app.all("/mcp", (_req, res) => { res.setHeader("Allow", "POST"); res.sendStatus(405); });
  const errors: ErrorRequestHandler = (_error, _req, res, _next) => {
    if (!res.headersSent) res.status(400).json({ error: "invalid_request" });
  };
  app.use(errors);
  return app;
}
