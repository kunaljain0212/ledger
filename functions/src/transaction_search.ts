import * as admin from "firebase-admin";
import {
  Aggregates, Criteria, Totals, TxnLike as SearchTxn, addToAggregates,
  addToTotals, emptyAggregates, decodeCursor, encodeCursor, matches,
  planNarrow, pushableRange, sortSpec,
} from "./search";

export function jsonSafe(data: Record<string, unknown>): Record<string, unknown> {
  return Object.fromEntries(Object.entries(data).map(([key, value]) => [
    key, value instanceof admin.firestore.Timestamp ? value.toDate().toISOString() : value,
  ]));
}

const MAX_SCAN = 2000;
const SCAN_CHUNK = 200;

/** Shared by the app callable and MCP. Totals carry exact=false at the scan ceiling. */
export async function searchUserTransactions(
  db: admin.firestore.Firestore, uid: string, c: Criteria,
) {
  const limit = Math.min(Math.max(Math.trunc(c.limit ?? 50), 1), 100);
  const spec = sortSpec(c.sort);
  const narrow = planNarrow(c);
  const range = pushableRange(c, spec);
  const dir: "asc" | "desc" = spec.desc ? "desc" : "asc";
  const col = db.collection("users").doc(uid).collection("transactions");

  const build = (afterValue?: unknown, afterId?: string) => {
    let q: admin.firestore.Query = col.where("deleted", "==", false);
    if (narrow) {
      q = q.where(
        narrow.field,
        narrow.op as admin.firestore.WhereFilterOp,
        narrow.value
      );
    }
    if (range.from) q = q.where("date", ">=", range.from);
    // Dates are stored as full ISO strings (`2026-07-25T00:00:00.000`), so the
    // upper bound must run past end-of-day or same-day rows drop out.
    if (range.to) q = q.where("date", "<=", `${range.to}T99`);
    if (range.minMinor != null) q = q.where("amountMinor", ">=", range.minMinor);
    if (range.maxMinor != null) q = q.where("amountMinor", "<=", range.maxMinor);
    q = q
      .orderBy(spec.field, dir)
      // Second key makes the cursor stable when many rows share a sort value.
      .orderBy(admin.firestore.FieldPath.documentId(), dir);
    if (afterValue !== undefined && afterId) {
      q = q.startAfter(afterValue, col.doc(afterId));
    }
    return q.limit(SCAN_CHUNK);
  };

  const start = decodeCursor(c.cursor);
  let afterValue: unknown = start?.v;
  let afterId: string | undefined = start?.id;
  const rows: Record<string, unknown>[] = [];
  let scanned = 0;
  let exhausted = false;

  // The header's figures describe the whole result set, so the first page keeps
  // scanning past its own last row to count the rest. Later pages inherit those
  // figures rather than paying for the walk again.
  const wantTotals = !c.cursor;
  const totals: Totals = { count: 0, incomeMinor: 0, spendingMinor: 0 };
  // Insights reads the same walk: per-tag spend, per-day flow and the largest
  // expenses, over every matching row rather than the page.
  const aggregates: Aggregates = emptyAggregates();
  // Where the next page resumes. Held separately from the scan position, which
  // the totals walk pushes well past the end of this page.
  let pageEndValue: unknown;
  let pageEndId: string | undefined;
  let moreMatches = false;

  while (scanned < MAX_SCAN) {
    const snap = await build(afterValue, afterId).get();
    if (snap.empty) {
      exhausted = true;
      break;
    }
    for (const doc of snap.docs) {
      scanned++;
      const data = doc.data() as SearchTxn;
      afterValue = (data as Record<string, unknown>)[spec.field];
      afterId = doc.id;
      if (!matches(data, c)) continue;
      if (rows.length < limit) {
        rows.push({ id: doc.id, ...jsonSafe(doc.data()) });
        if (rows.length === limit) {
          pageEndValue = afterValue;
          pageEndId = afterId;
        }
      } else {
        moreMatches = true;
      }
      if (wantTotals) {
        addToTotals(data, totals);
        addToAggregates(data, aggregates, () => ({
          id: doc.id,
          ...jsonSafe(doc.data()),
        }));
      }
    }
    if (snap.size < SCAN_CHUNK) {
      exhausted = true;
      break;
    }
    // Nothing left to learn once the page is full and the totals are in hand.
    if (rows.length >= limit && !wantTotals) break;
  }

  // Resume from the page's last *returned* row, not the last scanned one. The
  // scan runs to the end of its 200-document chunk after the page is full (and,
  // on a first page, right to the end of the result set), so a cursor built from
  // the scan position would skip every match in between.
  //
  // A first page knows for certain whether anything follows, because the totals
  // walk already looked. Later pages hand back a cursor and let the next call
  // find out — at worst that costs one empty page, never a lost row.
  let nextCursor: string | null = null;
  if (pageEndId !== undefined && pageEndValue !== undefined) {
    if (!wantTotals || moreMatches) {
      nextCursor = encodeCursor({
        v: pageEndValue as string | number,
        id: pageEndId,
      });
    }
  }

  return {
    rows,
    nextCursor,
    degraded: !exhausted && rows.length < limit,
    scanned,
    // `exact` is false when MAX_SCAN cut the walk short: the figures are a floor,
    // not a total, and the client says so rather than quoting them flat.
    totals: wantTotals ? { ...totals, exact: exhausted } : null,
    aggregates: wantTotals ? aggregates : null,
  };
}

