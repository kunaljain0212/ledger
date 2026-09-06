/**
 * Server-side Activity search: the pure half.
 *
 * The app used to filter and sort the *loaded window* of transactions (the most
 * recent 200, growing on scroll), so "highest amount first" meant "highest of
 * what happened to be loaded". These helpers back a callable that ranks and
 * filters over the whole collection instead.
 *
 * Two ideas make that affordable in Firestore:
 *
 * 1. **One narrowing filter, everything else residual.** Firestore cannot
 *    express this feature's filter set in a single query (no substring search;
 *    an inequality dictates the ordering; the account filter is an OR across two
 *    fields). So the query carries the *most selective* criterion it can index,
 *    plus the ordering, and [matches] re-applies the full criteria in memory.
 *    That keeps the composite-index set small and, crucially, makes the server's
 *    semantics identical to the client's by construction — one predicate, not
 *    two implementations that drift.
 *
 * 2. **Write-time derived fields.** [derivedFields] collapses what Firestore
 *    can't query into things it can: search tokens (array-contains), both
 *    account ids in one array, and the `!=`-style flags as plain booleans.
 */

/** Ordering the client may ask for. */
export type Sort = "date_desc" | "date_asc" | "amount_desc" | "amount_asc";

/** Everything the Activity screen can filter by. */
export interface Criteria {
  /** Free text, matched as a substring exactly like the in-app search. */
  q?: string;
  /** `TransactionKind` name, or "split" — which is not a kind, see [matches]. */
  kind?: string;
  tagId?: string;
  /**
   * Tag ids whose *name* matches [q]. Resolved on the client (it holds every
   * tag synchronously), so a rename can never leave a stale name in the index.
   */
  tagIdsAny?: string[];
  /**
   * Restricts to this set of tag ids (an AND, unlike [tagIdsAny]). Used by the
   * Insights hand-off, where tapping a bar can carry several tags at once.
   */
  tagIdsIn?: string[];
  /** Include untagged rows too — the hand-off's set can contain a null tag. */
  untaggedIn?: boolean;
  /** Matches a transaction whose source **or** destination is this account. */
  accountId?: string;
  /** Inclusive `yyyy-MM-dd` bounds. */
  from?: string;
  to?: string;
  minMinor?: number;
  maxMinor?: number;
  uncategorized?: boolean;
  recurring?: boolean;
  split?: boolean;
  sort?: Sort;
  cursor?: string;
  limit?: number;
}

/** The stored fields these helpers read. */
export interface TxnLike {
  id?: string;
  title?: string;
  kind?: string;
  tagId?: string | null;
  amountMinor?: number;
  /** This user's own share of a shared expense; absent on everything else. */
  personalShareMinor?: number | null;
  date?: string;
  deleted?: boolean;
  recurringRuleId?: string | null;
  sharedExpenseId?: string | null;
  source?: { accountId?: string; subAccountId?: string; label?: string } | null;
  destination?: { accountId?: string; subAccountId?: string; label?: string } | null;
  searchTokens?: string[];
  accountIds?: string[];
  isSplit?: boolean;
  isRecurring?: boolean;
  isUncategorized?: boolean;
}

export interface Derived {
  searchTokens: string[];
  accountIds: string[];
  isSplit: boolean;
  isRecurring: boolean;
  isUncategorized: boolean;
}

/** Shortest token worth indexing, and the longest prefix kept per word. */
const MIN_TOKEN = 2;
const MAX_PREFIX = 12;

/** Hard cap on index entries per document, so one long note can't bloat it. */
const MAX_TOKENS = 220;

/**
 * Lowercased word prefixes, e.g. `"Zomato order"` → `zo, zom, …, zomato, or,
 * ord, …, order`. Prefixes (not substrings) keep the array small; the residual
 * [matches] still does a true substring test, so the tokens only ever *narrow*.
 */
export function tokenize(text: string | null | undefined): string[] {
  if (!text) return [];
  const out = new Set<string>();
  for (const word of text.toLowerCase().split(/[^a-z0-9]+/)) {
    if (word.length < MIN_TOKEN) continue;
    const stop = Math.min(word.length, MAX_PREFIX);
    for (let n = MIN_TOKEN; n <= stop; n++) out.add(word.slice(0, n));
  }
  return [...out];
}

/** The rupee integer as the app shows it — searching "3606" finds ₹3,606.50. */
export function rupeeDigits(amountMinor: number | undefined): string {
  return String(Math.trunc(Math.abs(amountMinor ?? 0) / 100));
}

/**
 * Index entries for one transaction, from on-document fields only. Tag names are
 * deliberately absent: they live in another document and would go stale on every
 * rename (the client resolves them into [Criteria.tagIdsAny] instead).
 */
export function searchTokensFor(t: TxnLike): string[] {
  const tokens = new Set<string>([
    ...tokenize(t.title),
    ...tokenize(t.source?.label),
    ...tokenize(t.destination?.label),
    ...tokenize(rupeeDigits(t.amountMinor)),
  ]);
  return [...tokens].slice(0, MAX_TOKENS);
}

export function derivedFields(t: TxnLike): Derived {
  const accountIds = [
    ...new Set(
      [t.source?.accountId, t.destination?.accountId].filter(
        (a): a is string => !!a
      )
    ),
  ];
  return {
    searchTokens: searchTokensFor(t),
    accountIds,
    isSplit: !!t.sharedExpenseId,
    isRecurring: !!t.recurringRuleId,
    isUncategorized: !t.tagId,
  };
}

/** True when the stored derived fields already match — the trigger's stop sign. */
export function derivedUnchanged(t: TxnLike, next: Derived): boolean {
  const sameList = (a: string[] | undefined, b: string[]) =>
    !!a && a.length === b.length && a.every((v, i) => v === b[i]);
  return (
    sameList(t.searchTokens, next.searchTokens) &&
    sameList(t.accountIds, next.accountIds) &&
    t.isSplit === next.isSplit &&
    t.isRecurring === next.isRecurring &&
    t.isUncategorized === next.isUncategorized
  );
}

/** `yyyy-MM-dd` of a stored date, which may carry a time component. */
function dayOf(date: string | undefined): string {
  return (date ?? "").slice(0, 10);
}

function substringHit(t: TxnLike, needle: string): boolean {
  const q = needle.trim().toLowerCase();
  if (!q) return true;
  return (
    (t.title ?? "").toLowerCase().includes(q) ||
    (t.source?.label ?? "").toLowerCase().includes(q) ||
    (t.destination?.label ?? "").toLowerCase().includes(q) ||
    rupeeDigits(t.amountMinor).includes(q)
  );
}

/**
 * The single source of truth for "does this row match?" — applied to every
 * candidate the query returns, and to the balance corrections the client merges
 * in. Mirrors `_matchesKind` / `_matchesQuery` / `_matchesAdvanced` in
 * `transactions_screen.dart`, including the quirk that a text query also matches
 * on tag *name* (via [Criteria.tagIdsAny]).
 */
export function matches(t: TxnLike, c: Criteria): boolean {
  if (t.deleted) return false;
  if (c.kind) {
    // "Split" is not a kind: it selects the expense entries belonging to a
    // shared expense (the payer's charge and a participant's own share).
    if (c.kind === "split") {
      if (!t.sharedExpenseId || t.kind !== "expense") return false;
    } else if (t.kind !== c.kind) {
      return false;
    }
  }
  if (c.q && c.q.trim()) {
    const byTag = !!(c.tagIdsAny?.length && t.tagId && c.tagIdsAny.includes(t.tagId));
    if (!byTag && !substringHit(t, c.q)) return false;
  }
  if (c.tagId && t.tagId !== c.tagId) return false;
  if (c.tagIdsIn?.length || c.untaggedIn) {
    const inSet = !!(t.tagId && c.tagIdsIn?.includes(t.tagId));
    if (!inSet && !(c.untaggedIn && !t.tagId)) return false;
  }
  if (c.from && dayOf(t.date) < c.from) return false;
  if (c.to && dayOf(t.date) > c.to) return false;
  if (c.accountId) {
    if (
      t.source?.accountId !== c.accountId &&
      t.destination?.accountId !== c.accountId
    ) {
      return false;
    }
  }
  const amount = t.amountMinor ?? 0;
  if (c.minMinor != null && amount < c.minMinor) return false;
  if (c.maxMinor != null && amount > c.maxMinor) return false;
  if (c.uncategorized && !!t.tagId) return false;
  if (c.recurring && !t.recurringRuleId) return false;
  if (c.split && !t.sharedExpenseId) return false;
  return true;
}

/**
 * The Activity header's figures, over *every* row matching the criteria rather
 * than the page being returned. Before this the client added up the page it had
 * loaded, so "50 shown · ₹45,371 out" described the first fifty rows while
 * reading as a total.
 */
export interface Totals {
  count: number;
  incomeMinor: number;
  spendingMinor: number;
}

/**
 * Folds one matching row into [Totals], mirroring the client's analytics rules
 * exactly — `TransactionKind.countsInAnalytics` and
 * `LedgerTransaction.analyticsMinor`:
 *
 * * transfers, adjustments and settlements move money without being income or
 *   spending, so they are counted but contribute nothing;
 * * a shared expense contributes only this user's own share;
 * * a refund nets against spending rather than counting as income.
 *
 * `count` includes every matching row, money-moving or not — it answers "how
 * many rows is this list", which is what the header says.
 */
export function addToTotals(t: TxnLike, into: Totals): void {
  into.count++;
  switch (t.kind) {
    case "income":
      into.incomeMinor += t.amountMinor ?? 0;
      break;
    case "expense":
      into.spendingMinor += t.personalShareMinor ?? t.amountMinor ?? 0;
      break;
    case "refund":
      into.spendingMinor -= t.amountMinor ?? 0;
      break;
  }
}

/**
 * The Insights aggregates, folded over the same walk that builds [Totals] — so
 * a filtered Insights screen costs the reads it already pays for the header
 * figures rather than a second pass over the ledger.
 *
 * Keyed by string rather than shaped per chart, because the client decides how
 * to bucket: a two-week window wants days, a year wants months.
 */
export interface Aggregates {
  /** Spend per tag id; untagged rows land under [UNCAT]. Refunds net off. */
  byTag: Record<string, number>;
  /** In/out per `yyyy-MM-dd`, so the client can bucket by day, week or month. */
  byDay: Record<string, { i: number; s: number }>;
  /** The biggest expenses by this user's own share, [LARGEST_COUNT] of them. */
  largest: Record<string, unknown>[];
}

/** Bucket key for rows with no tag — a real tag id can never look like this. */
export const UNCAT = "_uncat";

/** How many largest expenses the Insights card shows. */
export const LARGEST_COUNT = 3;

export function emptyAggregates(): Aggregates {
  return { byTag: {}, byDay: {}, largest: [] };
}

/**
 * Folds one matching row into [Aggregates], with the same analytics rules
 * [addToTotals] applies: only expenses and refunds move spending, a shared
 * expense counts this user's share, and a refund nets off rather than counting
 * as income.
 *
 * [makeRow] builds the JSON-safe document to keep when the row makes the
 * largest-expenses cut. A thunk, so serializing only happens for the handful of
 * rows that place rather than for every row the scan walks.
 */
export function addToAggregates(
  t: TxnLike,
  into: Aggregates,
  makeRow?: () => Record<string, unknown>
): void {
  const share = t.personalShareMinor ?? t.amountMinor ?? 0;
  // Only the money-moving kinds get a bucket: a month of transfers would
  // otherwise fill the day series with zero-flow entries the charts must skip.
  const flow = () => (into.byDay[dayOf(t.date)] ??= { i: 0, s: 0 });
  switch (t.kind) {
    case "income":
      flow().i += t.amountMinor ?? 0;
      break;
    case "expense": {
      flow().s += share;
      const tag = t.tagId || UNCAT;
      into.byTag[tag] = (into.byTag[tag] ?? 0) + share;
      // Kept sorted and truncated, so the walk holds three rows and not the
      // whole result set.
      const at = into.largest.findIndex(
        (r) =>
          ((r.personalShareMinor as number | null) ??
            (r.amountMinor as number) ??
            0) < share
      );
      if (at >= 0 || into.largest.length < LARGEST_COUNT) {
        const entry = makeRow ? makeRow() : { id: t.id, ...t };
        if (at >= 0) into.largest.splice(at, 0, entry);
        else into.largest.push(entry);
        if (into.largest.length > LARGEST_COUNT) {
          into.largest.length = LARGEST_COUNT;
        }
      }
      break;
    }
    case "refund": {
      flow().s -= t.amountMinor ?? 0;
      const tag = t.tagId || UNCAT;
      into.byTag[tag] = (into.byTag[tag] ?? 0) - (t.amountMinor ?? 0);
      break;
    }
  }
}

export interface SortSpec {
  field: "date" | "amountMinor";
  desc: boolean;
}

export function sortSpec(sort: Sort | undefined): SortSpec {
  switch (sort) {
    case "date_asc":
      return { field: "date", desc: false };
    case "amount_desc":
      return { field: "amountMinor", desc: true };
    case "amount_asc":
      return { field: "amountMinor", desc: false };
    default:
      return { field: "date", desc: true };
  }
}

/** One indexable equality/array filter to put in front of the scan. */
export interface Narrow {
  field: string;
  op: "==" | "array-contains" | "in";
  value: unknown;
}

/**
 * The most selective criterion Firestore can index for this request, or null to
 * scan in sort order. Ordered by how much each typically cuts:
 * a search token, then a tag, a kind, an account, and finally the booleans.
 *
 * A text query is only narrowable when it is *purely* textual: with
 * [Criteria.tagIdsAny] present the query is "text OR one of these tags", and a
 * token filter would drop the tag matches.
 */
export function planNarrow(c: Criteria): Narrow | null {
  const token = longestToken(c.q);
  if (token && !c.tagIdsAny?.length) {
    return { field: "searchTokens", op: "array-contains", value: token };
  }
  if (c.tagId) return { field: "tagId", op: "==", value: c.tagId };
  // `in` takes at most 10 values, and only when untagged rows aren't also wanted
  // (Firestore cannot express "one of these OR missing" in one filter).
  if (c.tagIdsIn?.length && c.tagIdsIn.length <= 10 && !c.untaggedIn) {
    return { field: "tagId", op: "in", value: c.tagIdsIn };
  }
  // "split" is not a stored kind — it maps to the derived flag below.
  if (c.kind && c.kind !== "split") {
    return { field: "kind", op: "==", value: c.kind };
  }
  if (c.accountId) {
    return { field: "accountIds", op: "array-contains", value: c.accountId };
  }
  if (c.kind === "split" || c.split) {
    return { field: "isSplit", op: "==", value: true };
  }
  if (c.recurring) return { field: "isRecurring", op: "==", value: true };
  if (c.uncategorized) {
    return { field: "isUncategorized", op: "==", value: true };
  }
  return null;
}

/**
 * The longest prefix token in a query — the rarest one, so the cheapest scan.
 * Capped at [MAX_PREFIX] to match what the index actually stores.
 */
export function longestToken(q: string | undefined): string | null {
  if (!q) return null;
  let best: string | null = null;
  for (const word of q.toLowerCase().split(/[^a-z0-9]+/)) {
    if (word.length < MIN_TOKEN) continue;
    const capped = word.slice(0, MAX_PREFIX);
    if (!best || capped.length > best.length) best = capped;
  }
  return best;
}

/**
 * A range filter can only travel with the query when it is on the field the
 * query already orders by — Firestore requires the ordering to lead with the
 * inequality. Otherwise it stays residual (and the scan gets longer, which is
 * what `degraded` in the response is about).
 */
export function pushableRange(
  c: Criteria,
  spec: SortSpec
): { from?: string; to?: string; minMinor?: number; maxMinor?: number } {
  if (spec.field === "date") return { from: c.from, to: c.to };
  return { minMinor: c.minMinor, maxMinor: c.maxMinor };
}

/**
 * Opaque page cursor: the sort value and id of the last *scanned* document (not
 * the last returned one — residual filtering means they differ), plus how many
 * of the client-merged corrections have been consumed.
 */
export interface Cursor {
  v: string | number;
  id: string;
  skipped?: number;
}

export function encodeCursor(c: Cursor): string {
  return Buffer.from(JSON.stringify(c), "utf8").toString("base64");
}

export function decodeCursor(raw: string | undefined): Cursor | null {
  if (!raw) return null;
  try {
    const parsed = JSON.parse(Buffer.from(raw, "base64").toString("utf8"));
    if (parsed && typeof parsed.id === "string" && parsed.v !== undefined) {
      return parsed as Cursor;
    }
    return null;
  } catch {
    return null;
  }
}
