# Ledger MCP

Ledger MCP exposes the signed-in user's Ledger account over Streamable HTTP.
Claude, ChatGPT, and other compatible clients use the same server and tools.
The deployed server is [https://ledger-app-5541fc-mcp.web.app/mcp](https://ledger-app-5541fc-mcp.web.app/mcp), version **1.1.1**.

The deployment uses project `ledger-app-5541fc`, Hosting site
`ledger-app-5541fc-mcp`, and the `ledgerMcp` function in `asia-south1`.
The Firebase web app is **Ledger MCP**
(`1:982264761107:web:b11495662336b6661428e6`). Google and email/password sign-in
are enabled, and the Hosting domain is authorized in Firebase Authentication.
Project-specific runtime configuration is in the gitignored
`functions/.env.ledger-app-5541fc` file.

All **134 backend tests pass** against the isolated demo Firestore emulator,
including shared-expense writes and statement reconciliation. Live checks
passed for health, discovery, unauthenticated access rejection, the hosted
consent page/cookie forwarding, Firebase identity verification, OAuth approval,
PKCE exchange, MCP initialization/read tools, write rejection for read-only
connections, refresh, and revocation. The deployed consent page also loaded in an isolated browser with working
Firebase sign-in handlers and write access initially unchecked. The API checks
used a disposable Firebase password identity; the identity and temporary OAuth records were removed, and
no financial transactions were created. Browser Google sign-in and actual
Claude/ChatGPT connections still need verification with the user's account.

Version 1.1.0 was also verified live through OAuth/MCP for friend discovery,
backdated statement reconciliation with the app closed, shared credit-card
expense creation, personal-share Insights, private categories and retry safety.
The check used two disposable accounts; all temporary financial/OAuth records
and both identities were removed.

## Tools and behavior

| Tool | Permission | Behavior |
| --- | --- | --- |
| `get_ledger_context` | Read | Ledger currency and current server time |
| `list_accounts` | Read | Active accounts, sub-accounts, IDs and balances |
| `list_tags` | Read | Active tag names and IDs |
| `list_friends` | Read | Active friend connections, names/emails and connection IDs |
| `list_card_statements` | Read | A card's generated cycles with amounts paid and outstanding |
| `get_transaction` | Read | One entry, including its concurrency `version` |
| `search_transactions` | Read | Filters, pagination, first-page totals and aggregates |
| `get_insights` | Read | Income, net spending, tag/day breakdowns and largest expenses for explicit dates |
| `create_transaction` | Write | Expense, income, transfer or refund with atomic balance and unsettled-statement changes |
| `create_shared_expense` | Write | A bill you paid, split with an existing friend using equal, exact or ratio allocation |
| `record_card_statement_payment` | Write | Record an actual bill payment as a transfer and allocate it to statements atomically |
| `reconcile_card_statement` | Write | Attach existing purchases, refunds and cashback to an unsettled statement without moving money |
| `update_transaction` | Write | Replace ordinary transaction fields, reversing old effects before applying new ones |
| `delete_transaction` | Write | Soft-delete an ordinary transaction and reverse balances exactly once |

Amounts are integer minor units, using the ledger's configured currency. For
example, INR 450.00 is `45000`. Dates are local `YYYY-MM-DD` values with an
explicit timezone. Account and tag IDs must come from discovery tools. As in
the app, expense/income entries can have no account; the agent instructions
require the user's agreement rather than silently dropping an ambiguous account.

Creation requires an `idempotencyKey`. A retry uses the same key and identical
input; reusing a key with different input fails. A deleted entry is never
resurrected by a creation retry. Editing/deleting requires `expectedVersion`
from a fresh `get_transaction`; this uses Firestore's full commit timestamp,
not a timestamp rounded to milliseconds. Stale writes fail.

Shared expense creation supports the app's existing two-person model: the
signed-in user is the payer, selects their own account and one active friend
from `list_friends`, and chooses equal, exact or ratio allocation. `includeSelf`
can exclude the payer's share. Exact amounts must add up to the bill; the
friend's share must be positive. Equal/ratio rounding goes to the payer, or the
friend when the payer is excluded, matching the app. Retries use the same key
and payload and never duplicate the expense or debit.

The shared expense and payer ledger entry are committed together. The payer's
account/card moves by the full bill, while spending analytics count only the
payer's own share. The shared document is visible to that friend, so tools must
only create it on the user's request. The tag and account reference remain on
the payer's private ledger. No private friend profiles or accounts are read or
written; each participant's existing app reconciliation still books their own
share. Recording a bill paid by someone else, editing/cancelling shared
expenses, settlements and recurring entries remain managed in the app.

Use `record_card_statement_payment` for money already paid from an asset account
to a credit card. Provide both account and sub-account IDs, the amount, currency,
and local payment date. The tool applies the payment to the oldest outstanding
statement first. Any excess goes to the newest outstanding statement. If none
are outstanding, the transfer still posts. The transfer does not count as
spending. Generic transaction updates and deletions cannot change this payment.

Backdated MCP purchases, refunds and card income tagged Cashback update an existing unsettled statement
inside the same database transaction as the ledger row and balance changes;
opening the app is unnecessary. Ordinary edits/deletes reverse/reapply their
statement contribution atomically. A touched cycle also absorbs previously
unassigned charges/refunds from its complete date range without moving their
balances again. Saved cycle boundaries are authoritative, and payments,
opening balances and due dates are preserved. A zero-valued cycle with no
payment accepts a first late charge; fully paid or explicitly marked-paid
statements remain closed. This reconciles existing statements; it does not
replace the app's initial statement generation.

Credit-card bill payments are managed in the app. A transfer into
a credit-card account is rejected because statement-payment allocations also
need updating. Card purchases and refunds are supported.

Search and Insights share the app's backend calculation. Refunds reduce
spending; transfers, settlements and adjustments contribute no income/spending;
shared expenses use the user's personal share. Aggregates are capped at 2,000
scanned documents and report `exact: false` when incomplete. Agents must not
present these as complete totals. The separate balance-adjustment audit
collection is not exposed by transaction search. MCP does not read phone
notifications, messages or banking apps.

## Currency compatibility

The API returns `currency` as an ISO code (for example `INR`) and
`currencyLabel` as the original stored display value (for example `₹ INR`).
Use `currency` in write requests. Legacy labels are normalized consistently
when reading ledger settings, accounts, sub-accounts, historical transactions
and statement currencies. Existing stored labels are preserved, new writes use
ISO codes, and genuine cross-currency writes remain rejected. This applies to
both personal and shared expenses.

Version 1.1.1 was verified live with legacy-labelled disposable ledger settings,
accounts, sub-accounts, transactions and statements. Personal and shared writes,
statement updates, retry safety and Insights passed; labels remained unchanged.
All temporary financial/OAuth records and test identities were removed.

## Connection and ownership

The architecture is:

```text
Agent → dedicated Firebase Hosting origin → ledgerMcp Cloud Function
      → authenticated Ledger service → users/{Firebase uid}/… in Firestore
```

OAuth uses PKCE S256, dynamic client registration, single-use authorization
codes, audience-bound opaque access tokens, rotating refresh tokens, and token
revocation. Google or email/password sign-in is handled by the Firebase web SDK;
only the resulting Firebase ID token reaches the approval endpoint. The browser
uses in-memory authentication persistence, a request-bound HttpOnly CSRF cookie,
and explicit connection approval. The cookie is named `__session` because
Firebase Hosting strips other cookie names before forwarding to Functions.
Write access starts unchecked and is optional. Initial permission discovery
advertises both supported scopes so clients can offer that choice; connections
that request or approve only read access remain read-only.

An agent never supplies a Firebase uid or receives service-account credentials.
Read-only connections do not register write tools, and direct calls to those
tool names fail. All Admin SDK references are rooted in the verified user's
path because Admin SDK calls bypass Firestore rules.

Access tokens last at most one hour. A connection expires after 30 days and must
then be reauthorized. Refresh-token replay revokes its entire connection.
`POST /revoke` accepts an access or refresh token and revokes the connection.
Disabling/deleting the Firebase user or globally revoking their sessions also
invalidates access. Old anonymous Ledger identities must first be linked to a
Google/email account **inside Ledger** to preserve their existing uid and data.

OAuth state lives in `_mcpClients`, `_mcpPending`, `_mcpCodes`, `_mcpGrants`,
and `_mcpTokens`. Existing Firestore rules deny client access to these top-level
collections. Credentials/codes used by agents are hashed in document IDs;
confidential OAuth client registration secrets are stored by the SDK's client
store and must remain server-only. Do not add public read rules for these paths.

## Deployment configuration

Use the existing project, `ledger-app-5541fc`, so the MCP sees the same accounts
as the app. Required setup:

1. Firebase CLI access with permission to deploy Functions and Hosting, create
   a web app/site, and configure Authentication.
2. The project's Blaze billing plan for Cloud Functions.
3. A Firebase **web app** in this project. Native Android/iOS configuration is
   insufficient for browser Google sign-in. Registering a web app does not
   require building/deploying the Flutter app for web.
4. Google and/or Email/Password enabled in Firebase Authentication, matching the
   identity used in Ledger.
5. A dedicated Hosting site. This deployment uses
   `ledger-app-5541fc-mcp`, which is already created and bound to the `ledger-mcp` target.

For a fresh project, create the web app in Firebase Console → Project settings → Your apps → Add app
→ Web, or use the CLI. Copy its public `apiKey`, `authDomain`, `projectId` and
`appId` into `functions/.env.ledger-app-5541fc` using
[`functions/.env.example`](../functions/.env.example).
No OpenAI or Anthropic API key is needed for MCP: the connected agent performs
language/image interpretation. The existing voice parser remains a separate
feature with its own OpenAI secret.

The existing Hosting site and target were provisioned with these commands from
the repository root; rerunning the create command is unnecessary:

```bash
firebase hosting:sites:create ledger-app-5541fc-mcp --project ledger-app-5541fc
firebase target:apply hosting ledger-mcp ledger-app-5541fc-mcp --project ledger-app-5541fc
```

In Firebase Authentication → Settings → Authorized domains, add
`ledger-app-5541fc-mcp.web.app`. Verify that the web API key restrictions allow
the Hosting origin and the Firebase Authentication APIs. Keep
`authDomain=ledger-app-5541fc.firebaseapp.com` unless a custom Firebase Auth
domain has been configured separately.

The Hosting URL must match `MCP_PUBLIC_URL` exactly. The function requires a
dedicated HTTPS origin so OAuth endpoints and discovery documents resolve at
the origin root. Do not connect clients to the raw `cloudfunctions.net` URL.

With Node 22, install, test and deploy:

```bash
cd functions
npm ci
npm run build
npm test -- --runInBand
npm run test:emulator
cd ..
firebase deploy --only functions:ledgerMcp,hosting:ledger-mcp,firestore:rules --project ledger-app-5541fc
```

The Firestore rules protect statement payment transfers against ordinary app
edits that would leave allocations out of sync. The command does not deploy
unrelated scheduled functions. The MCP function needs access to the existing
Firestore database and Firebase Authentication; resolve any service-account
permission error without distributing its credentials to agents. Existing
Firestore indexes must already be deployed for transaction search.

Optionally enable Firestore TTL on field `expireAt` for `_mcpPending`,
`_mcpCodes`, `_mcpTokens` and `_mcpGrants` to clean up expired OAuth data.
Expiry is enforced in the code even without TTL. Keep `_mcpClients` persistent
so clients can reconnect.

## Verify and connect

For this deployment, verify these public endpoints:

```bash
curl --fail https://ledger-app-5541fc-mcp.web.app/health
curl --fail https://ledger-app-5541fc-mcp.web.app/.well-known/oauth-authorization-server
curl --fail https://ledger-app-5541fc-mcp.web.app/.well-known/oauth-protected-resource/mcp
curl -i -X POST https://ledger-app-5541fc-mcp.web.app/mcp \
  -H 'Content-Type: application/json' -d '{}'
```

The final request must return `401` and advertise `resource_metadata` in
`WWW-Authenticate`. OAuth metadata must advertise this same origin and resource
URL. Inspect the consent page at desktop and mobile widths during sign-in.

**Claude:** add a custom connector with the deployed URL ending in `/mcp`, then
connect and sign in with the same identity used in Ledger. Start read-only and
ask it to list accounts and summarize a date range. Reconnect with write access
when needed. See [Claude's remote MCP connection instructions](https://support.claude.com/en/articles/11175166-get-started-with-custom-connectors-using-remote-mcp).

**ChatGPT and other clients:** use their remote MCP/custom-app connection flow
with that same `/mcp` URL and OAuth. Availability and setup depend on the client
and workspace configuration; no client-specific adapter is required by the
server. Actual client compatibility must be verified with a deployed connection.

To verify writes, explicitly record a recognizable test expense, check it in
Ledger and confirm its balance effect, then delete that exact entry and verify
the reversal. Check a read-only connection cannot create a transaction. Confirm
revocation makes subsequent requests fail. Use an account you intend to test;
do not silently create/delete real financial entries during deployment checks.

## Updating an existing connector

Refresh the Ledger MCP connection to discover new tools. Version 1.2.0 adds
`list_card_statements` and `record_card_statement_payment`. Recording payments
and creating splits require write access. The server URL and OAuth scopes stay
the same, and these tools require no app update.

## Local tests and maintenance

`npm test` runs pure tests and skips emulator integration tests when
`FIRESTORE_EMULATOR_HOST` is absent. `npm run test:emulator` runs all tests
against `demo-ledger-mcp`, including transaction concurrency, ownership,
pagination/aggregates, equal/exact/ratio splits, friend/account ownership,
private tags, personal-share analytics, backdated statement membership and
refunds, settled-cycle protection, statement-generation races, OAuth discovery,
PKCE/token exchange, read-only consent,
refresh replay, revocation, and invalid approval/redirect/resource requests.
Firebase identity verification is mocked in the integration suite; real Google
and email sign-in are deployment checks, not covered by that mock.

The OpenAI SDK was upgraded to v6 to support Zod v4 alongside MCP. The existing
voice parser still uses Chat Completions; verify voice capture in the app after
the next deployment of that callable. Compatible transitive security updates
are included in the lockfile. Remaining npm audit findings are moderate `uuid`
dependencies under the existing Firebase Admin stack; resolving those requires
a separate Firebase Admin major upgrade.

Do not log transaction payloads, amounts, names, balances, authorization headers,
Firebase ID tokens or OAuth credentials. HTTP rate limits are process-local and
bounded by the function's instance limit; broader public rollout may require a
shared abuse-control layer.
