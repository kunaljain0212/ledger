import { createHash, randomBytes, randomUUID } from "crypto";
import { Response } from "express";
import { auth, firestore } from "firebase-admin";
import { OAuthServerProvider, AuthorizationParams } from "@modelcontextprotocol/sdk/server/auth/provider.js";
import { OAuthClientInformationFull, OAuthTokens, OAuthTokenRevocationRequest } from "@modelcontextprotocol/sdk/shared/auth.js";
import { InvalidGrantError, InvalidScopeError, InvalidTargetError, InvalidTokenError, InvalidClientMetadataError } from "@modelcontextprotocol/sdk/server/auth/errors.js";
import { AuthInfo } from "@modelcontextprotocol/sdk/server/auth/types.js";
import { READ_SCOPE, WRITE_SCOPE, SCOPES, CONNECTION_COOKIE } from "./schemas";

const ACCESS_SECONDS = 3600;
const GRANT_SECONDS = 30 * 24 * 3600;
const CODE_SECONDS = 300;
const now = () => Math.floor(Date.now() / 1000);
const secret = () => randomBytes(32).toString("base64url");
export const hash = (value: string) => createHash("sha256").update(value).digest("hex");
type Grant = {
  uid: string; clientId: string; scopes: string[]; resource: string;
  expiresAt: number; revoked: boolean; authorizedAt: number;
};
type Credential = { grantId: string; expiresAt: number; clientId: string; type: "access" | "refresh" };

/** Opaque credentials are hashed at rest; a revocable grant binds uid, client, audience and scopes. */
export class LedgerOAuthProvider implements OAuthServerProvider {
  private readonly clients;
  private readonly pending;
  private readonly codes;
  private readonly tokens;
  private readonly grants;
  readonly resource: URL;
  readonly clientsStore;

  constructor(private readonly db: firestore.Firestore, private readonly firebaseAuth: auth.Auth, readonly baseUrl: URL) {
    this.resource = new URL("/mcp", baseUrl);
    this.clients = db.collection("_mcpClients");
    this.pending = db.collection("_mcpPending");
    this.codes = db.collection("_mcpCodes");
    this.tokens = db.collection("_mcpTokens");
    this.grants = db.collection("_mcpGrants");
    this.clientsStore = {
      getClient: async (clientId: string): Promise<OAuthClientInformationFull | undefined> => {
        const client = await this.clients.doc(hash(clientId)).get();
        return client.exists ? client.data() as OAuthClientInformationFull : undefined;
      },
      registerClient: async (client: Omit<OAuthClientInformationFull, "client_id" | "client_id_issued_at">) => {
        if (!client.redirect_uris.length || client.redirect_uris.length > 10) throw new InvalidClientMetadataError("Provide 1–10 redirect URIs.");
        for (const uri of client.redirect_uris) {
          const url = new URL(uri);
          const loopback = ["localhost", "127.0.0.1", "[::1]"].includes(url.hostname);
          if ((url.protocol !== "https:" && !(url.protocol === "http:" && loopback)) || url.hash || url.username || url.password) {
            throw new InvalidClientMetadataError("Redirect URIs must use HTTPS, or HTTP on loopback for local clients.");
          }
        }
        // Public clients use PKCE; the SDK also supports confidential clients.
        const full = { ...client, client_id: randomUUID(), client_id_issued_at: now() } as OAuthClientInformationFull;
        await this.clients.doc(hash(full.client_id)).create(JSON.parse(JSON.stringify(full)));
        return full;
      },
    };
  }

  private checkResource(resource?: URL) {
    if (resource && resource.href !== this.resource.href) throw new InvalidTargetError("Unknown resource.");
  }

  async authorize(client: OAuthClientInformationFull, params: AuthorizationParams, res: Response): Promise<void> {
    this.checkResource(params.resource);
    const scopes = params.scopes?.length ? [...new Set(params.scopes)] : [READ_SCOPE];
    if (scopes.some(scope => !SCOPES.includes(scope)) || !scopes.includes(READ_SCOPE)) {
      throw new InvalidScopeError("ledger:read is required; ledger:write is optional.");
    }
    const pendingId = secret();
    const csrf = secret();
    await this.pending.doc(hash(pendingId)).create({
      clientId: client.client_id, clientName: client.client_name ?? "MCP client",
      redirectUri: params.redirectUri, state: params.state ?? null,
      scopes, codeChallenge: params.codeChallenge, csrfHash: hash(csrf),
      expiresAt: now() + CODE_SECONDS, expireAt: firestore.Timestamp.fromMillis(Date.now() + CODE_SECONDS * 1000),
    });
    res.cookie(CONNECTION_COOKIE, csrf, { secure: true, httpOnly: true, sameSite: "lax", path: "/", maxAge: CODE_SECONDS * 1000 });
    res.redirect(new URL(`/connect?request=${pendingId}`, this.baseUrl).href);
  }

  async connectionRequest(pendingId: string, csrf: string) {
    const snapshot = await this.pending.doc(hash(pendingId)).get();
    const data = snapshot.data();
    if (!data || data.expiresAt <= now() || data.csrfHash !== hash(csrf)) throw new InvalidGrantError("Connection request expired. Start again from your agent.");
    return data;
  }

  async approve(pendingId: string, csrf: string, idToken: string, allowWrite: boolean) {
    const identity = await this.firebaseAuth.verifyIdToken(idToken, true);
    if (!["google.com", "password"].includes(identity.firebase.sign_in_provider)) {
      throw new InvalidGrantError("Use your Ledger Google or email account. Link anonymous accounts in Ledger first.");
    }
    const code = secret();
    const pendingRef = this.pending.doc(hash(pendingId));
    const data = await this.db.runTransaction(async tx => {
      const snap = await tx.get(pendingRef);
      const pending = snap.data();
      if (!pending || pending.expiresAt <= now() || pending.csrfHash !== hash(csrf)) throw new InvalidGrantError("Connection request expired.");
      const scopes = pending.scopes.filter((scope: string) => scope !== WRITE_SCOPE || allowWrite);
      tx.create(this.codes.doc(hash(code)), {
        uid: identity.uid, clientId: pending.clientId, redirectUri: pending.redirectUri,
        codeChallenge: pending.codeChallenge, scopes, expiresAt: now() + CODE_SECONDS,
        expireAt: firestore.Timestamp.fromMillis(Date.now() + CODE_SECONDS * 1000),
      });
      tx.delete(pendingRef);
      return pending;
    });
    const redirect = new URL(data.redirectUri);
    redirect.searchParams.set("code", code);
    if (data.state != null) redirect.searchParams.set("state", data.state);
    return redirect.href;
  }

  async challengeForAuthorizationCode(client: OAuthClientInformationFull, code: string): Promise<string> {
    const data = (await this.codes.doc(hash(code)).get()).data();
    if (!data || data.clientId !== client.client_id || data.expiresAt <= now()) throw new InvalidGrantError("Invalid authorization code.");
    return data.codeChallenge;
  }

  async exchangeAuthorizationCode(client: OAuthClientInformationFull, code: string, _verifier?: string, redirectUri?: string, resource?: URL): Promise<OAuthTokens> {
    this.checkResource(resource);
    return this.db.runTransaction(async tx => {
      const ref = this.codes.doc(hash(code));
      const data = (await tx.get(ref)).data();
      if (!data || data.clientId !== client.client_id || data.expiresAt <= now() || data.redirectUri !== redirectUri) {
        throw new InvalidGrantError("Invalid authorization code or redirect URI.");
      }
      const grantId = randomUUID();
      const grant: Grant = {
        uid: data.uid, clientId: client.client_id, scopes: data.scopes, resource: this.resource.href,
        expiresAt: now() + GRANT_SECONDS, revoked: false, authorizedAt: now(),
      };
      tx.delete(ref);
      tx.create(this.grants.doc(grantId), { ...grant, expireAt: firestore.Timestamp.fromMillis(grant.expiresAt * 1000) });
      return this.issue(tx, grantId, grant);
    });
  }

  private issue(tx: firestore.Transaction, grantId: string, grant: Grant): OAuthTokens {
    const access = secret();
    const refresh = secret();
    for (const [token, type, expiresAt] of [
      [access, "access", Math.min(now() + ACCESS_SECONDS, grant.expiresAt)],
      [refresh, "refresh", grant.expiresAt],
    ] as const) {
      tx.create(this.tokens.doc(hash(token)), { grantId, clientId: grant.clientId, type, expiresAt, expireAt: firestore.Timestamp.fromMillis(expiresAt * 1000) });
    }
    return { access_token: access, token_type: "Bearer", expires_in: Math.min(ACCESS_SECONDS, grant.expiresAt - now()), refresh_token: refresh, scope: grant.scopes.join(" ") };
  }

  async exchangeRefreshToken(client: OAuthClientInformationFull, token: string, scopes?: string[], resource?: URL): Promise<OAuthTokens> {
    this.checkResource(resource);
    return this.db.runTransaction(async tx => {
      const ref = this.tokens.doc(hash(token));
      const credential = (await tx.get(ref)).data() as Credential | undefined;
      if (!credential || credential.type !== "refresh" || credential.clientId !== client.client_id || credential.expiresAt <= now()) throw new InvalidGrantError("Invalid refresh token.");
      const grantRef = this.grants.doc(credential.grantId);
      const grant = (await tx.get(grantRef)).data() as Grant | undefined;
      if (!grant || grant.revoked || grant.expiresAt <= now()) throw new InvalidGrantError("Connection expired or revoked.");
      if (scopes?.some(scope => !grant.scopes.includes(scope))) throw new InvalidScopeError("Cannot increase permissions during refresh.");
      if (scopes && !scopes.includes(READ_SCOPE)) throw new InvalidScopeError("ledger:read is required.");
      // Keep revoked/rotated refresh records until TTL so replay revokes the whole family.
      if ((credential as Credential & { consumed?: boolean }).consumed) {
        tx.update(grantRef, { revoked: true });
        return null;
      }
      tx.update(ref, { consumed: true });
      const narrowed = scopes ? { ...grant, scopes } : grant;
      tx.update(grantRef, { scopes: narrowed.scopes });
      return this.issue(tx, credential.grantId, narrowed);
    }).then(tokens => {
      if (!tokens) throw new InvalidGrantError("Refresh token replay detected; reconnect your agent.");
      return tokens;
    });
  }

  async verifyAccessToken(token: string): Promise<AuthInfo> {
    const credential = (await this.tokens.doc(hash(token)).get()).data() as Credential | undefined;
    if (!credential || credential.type !== "access" || credential.expiresAt <= now()) throw new InvalidTokenError("Invalid access token.");
    const grant = (await this.grants.doc(credential.grantId).get()).data() as Grant | undefined;
    if (!grant || grant.revoked || grant.expiresAt <= now() || grant.resource !== this.resource.href) throw new InvalidTokenError("Connection expired or revoked.");
    // Deleted/disabled Firebase users and global session revocation take effect on every request.
    const user = await this.firebaseAuth.getUser(grant.uid).catch((error: { code?: string }) => {
      if (error.code === "auth/user-not-found") throw new InvalidTokenError("Account access revoked.");
      throw error;
    });
    if (user.disabled || (user.tokensValidAfterTime && grant.authorizedAt < Date.parse(user.tokensValidAfterTime) / 1000)) throw new InvalidTokenError("Account access revoked.");
    return { token, clientId: grant.clientId, scopes: grant.scopes, expiresAt: credential.expiresAt, resource: this.resource, extra: { uid: grant.uid } };
  }

  async revokeToken(client: OAuthClientInformationFull, request: OAuthTokenRevocationRequest): Promise<void> {
    const credential = (await this.tokens.doc(hash(request.token)).get()).data() as Credential | undefined;
    if (credential?.clientId === client.client_id) await this.grants.doc(credential.grantId).update({ revoked: true });
  }
}
