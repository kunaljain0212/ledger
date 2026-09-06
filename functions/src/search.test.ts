import {
  Criteria,
  Totals,
  TxnLike,
  UNCAT,
  addToAggregates,
  addToTotals,
  emptyAggregates,
  decodeCursor,
  derivedFields,
  derivedUnchanged,
  encodeCursor,
  longestToken,
  matches,
  planNarrow,
  pushableRange,
  sortSpec,
  tokenize,
} from "./search";

const txn = (over: Partial<TxnLike> = {}): TxnLike => ({
  id: "t1",
  title: "Zomato order",
  kind: "expense",
  tagId: "dine",
  amountMinor: 360650,
  date: "2026-07-25",
  deleted: false,
  source: { accountId: "hdfc", subAccountId: "sav", label: "HDFC · Savings" },
  ...over,
});

describe("tokenize", () => {
  test("keeps lowercased prefixes of each word, from two characters up", () => {
    expect(tokenize("Zomato")).toEqual(["zo", "zom", "zoma", "zomat", "zomato"]);
  });

  test("splits on punctuation and skips single characters", () => {
    expect(tokenize("A · b12")).toEqual(["b1", "b12"]);
  });

  test("caps very long words so one note cannot bloat the index", () => {
    const tokens = tokenize("supercalifragilistic");
    expect(tokens[tokens.length - 1]).toBe("supercalifra"); // 12 chars
  });

  test("empty input indexes nothing", () => {
    expect(tokenize(undefined)).toEqual([]);
    expect(tokenize("")).toEqual([]);
  });
});

describe("derivedFields", () => {
  test("collapses what Firestore cannot query into what it can", () => {
    const d = derivedFields(
      txn({
        destination: { accountId: "icici", subAccountId: "cc", label: "ICICI · Card" },
        sharedExpenseId: "x",
        recurringRuleId: null,
        tagId: null,
      })
    );
    expect(d.accountIds).toEqual(["hdfc", "icici"]);
    expect(d.isSplit).toBe(true);
    expect(d.isRecurring).toBe(false);
    expect(d.isUncategorized).toBe(true);
    // The rupee integer is searchable, not the paise.
    expect(d.searchTokens).toContain("3606");
    expect(d.searchTokens).toContain("zomato");
    expect(d.searchTokens).toContain("hdfc");
  });

  test("tag names are never indexed — a rename must not leave a stale token", () => {
    expect(derivedFields(txn()).searchTokens).not.toContain("dining");
  });

  test("recomputing an indexed document is a no-op (the trigger's stop sign)", () => {
    const t = txn();
    const first = derivedFields(t);
    expect(derivedUnchanged({ ...t, ...first }, derivedFields({ ...t, ...first }))).toBe(true);
    expect(derivedUnchanged(t, first)).toBe(false);
  });
});

describe("matches — one predicate for both the query results and the merged corrections", () => {
  const c = (over: Criteria = {}): Criteria => over;

  test("a deleted row never matches", () => {
    expect(matches(txn({ deleted: true }), c())).toBe(false);
  });

  test("text matches title, account label or the rupee integer, as a substring", () => {
    expect(matches(txn(), c({ q: "omato" }))).toBe(true); // mid-word
    expect(matches(txn(), c({ q: "savings" }))).toBe(true);
    expect(matches(txn(), c({ q: "3606" }))).toBe(true);
    expect(matches(txn(), c({ q: "50" }))).toBe(false); // paise are not searched
    expect(matches(txn(), c({ q: "swiggy" }))).toBe(false);
  });

  test("a text query also matches on tag name, resolved to ids by the client", () => {
    expect(matches(txn(), c({ q: "dining", tagIdsAny: ["dine"] }))).toBe(true);
    expect(matches(txn({ tagId: "rent" }), c({ q: "dining", tagIdsAny: ["dine"] }))).toBe(
      false
    );
  });

  test("split is not a kind: it needs a shared expense on an expense row", () => {
    expect(matches(txn({ sharedExpenseId: "x" }), c({ kind: "split" }))).toBe(true);
    expect(matches(txn(), c({ kind: "split" }))).toBe(false);
    expect(
      matches(txn({ kind: "settlement", sharedExpenseId: "s1" }), c({ kind: "split" }))
    ).toBe(false);
  });

  test("dates compare by day even when the stored value carries a time", () => {
    const t = txn({ date: "2026-07-25T18:30:00.000" });
    expect(matches(t, c({ from: "2026-07-25", to: "2026-07-25" }))).toBe(true);
    expect(matches(t, c({ from: "2026-07-26" }))).toBe(false);
  });

  test("the account filter is an OR across both sides", () => {
    const t = txn({
      destination: { accountId: "icici", subAccountId: "cc", label: "ICICI · Card" },
    });
    expect(matches(t, c({ accountId: "icici" }))).toBe(true);
    expect(matches(t, c({ accountId: "sbi" }))).toBe(false);
  });

  test("the Insights hand-off can carry several tags, and untagged with them", () => {
    expect(matches(txn(), c({ tagIdsIn: ["dine", "rent"] }))).toBe(true);
    expect(matches(txn(), c({ tagIdsIn: ["rent"] }))).toBe(false);
    expect(matches(txn({ tagId: null }), c({ tagIdsIn: ["rent"] }))).toBe(false);
    expect(
      matches(txn({ tagId: null }), c({ tagIdsIn: ["rent"], untaggedIn: true }))
    ).toBe(true);
  });

  test("amount range, uncategorized, recurring and split flags", () => {
    expect(matches(txn(), c({ minMinor: 400000 }))).toBe(false);
    expect(matches(txn(), c({ maxMinor: 400000 }))).toBe(true);
    expect(matches(txn(), c({ uncategorized: true }))).toBe(false);
    expect(matches(txn({ tagId: null }), c({ uncategorized: true }))).toBe(true);
    expect(matches(txn(), c({ recurring: true }))).toBe(false);
    expect(matches(txn({ recurringRuleId: "r1" }), c({ recurring: true }))).toBe(true);
    expect(matches(txn({ sharedExpenseId: "x" }), c({ split: true }))).toBe(true);
  });
});

describe("planNarrow — the one indexable filter in front of the scan", () => {
  test("a search token wins, because it is the rarest", () => {
    expect(planNarrow({ q: "zomato order", tagId: "dine" })).toEqual({
      field: "searchTokens",
      op: "array-contains",
      value: "zomato",
    });
  });

  test("a tag-name query cannot narrow by token — that would drop the tag matches", () => {
    // "text OR one of these tags": a token filter would exclude the tag hits, so
    // there is nothing safe to push down and the scan runs in sort order.
    expect(planNarrow({ q: "dining", tagIdsAny: ["dine"] })).toBeNull();
    // An explicit tag filter is an AND, so it still narrows.
    expect(planNarrow({ q: "dining", tagIdsAny: ["dine"], tagId: "dine" })).toEqual({
      field: "tagId",
      op: "==",
      value: "dine",
    });
  });

  test("a multi-tag hand-off narrows with `in`, unless untagged rows are wanted", () => {
    expect(planNarrow({ tagIdsIn: ["dine", "rent"] })).toEqual({
      field: "tagId",
      op: "in",
      value: ["dine", "rent"],
    });
    // "one of these OR missing" is not one Firestore filter — scan instead.
    expect(planNarrow({ tagIdsIn: ["dine"], untaggedIn: true })).toBeNull();
  });

  test("split maps to the derived flag, never to a stored kind", () => {
    expect(planNarrow({ kind: "split" })).toEqual({
      field: "isSplit",
      op: "==",
      value: true,
    });
    expect(planNarrow({ kind: "expense" })).toEqual({
      field: "kind",
      op: "==",
      value: "expense",
    });
  });

  test("falls through to the account, then the flags, then nothing", () => {
    expect(planNarrow({ accountId: "hdfc" })?.field).toBe("accountIds");
    expect(planNarrow({ recurring: true })?.field).toBe("isRecurring");
    expect(planNarrow({ uncategorized: true })?.field).toBe("isUncategorized");
    expect(planNarrow({ from: "2026-07-01" })).toBeNull();
  });

  test("longestToken picks the rarest word and respects the index cap", () => {
    expect(longestToken("a zomato of")).toBe("zomato");
    expect(longestToken("supercalifragilistic")).toBe("supercalifra");
    expect(longestToken("a b")).toBeNull();
  });
});

describe("sort and range pushdown", () => {
  test("date descending is the default", () => {
    expect(sortSpec(undefined)).toEqual({ field: "date", desc: true });
    expect(sortSpec("amount_asc")).toEqual({ field: "amountMinor", desc: false });
  });

  test("a range only travels with the query when it is on the ordered field", () => {
    const c: Criteria = { from: "2026-07-01", minMinor: 1000 };
    expect(pushableRange(c, sortSpec("date_desc"))).toEqual({
      from: "2026-07-01",
      to: undefined,
    });
    expect(pushableRange(c, sortSpec("amount_desc"))).toEqual({
      minMinor: 1000,
      maxMinor: undefined,
    });
  });
});

describe("cursor", () => {
  test("round-trips the last scanned position", () => {
    const c = { v: 360650, id: "t1", skipped: 3 };
    expect(decodeCursor(encodeCursor(c))).toEqual(c);
  });

  test("garbage decodes to null rather than throwing", () => {
    expect(decodeCursor("not-base64-json")).toBeNull();
    expect(decodeCursor(undefined)).toBeNull();
  });
});

describe("addToTotals", () => {
  const fold = (rows: TxnLike[]) => {
    const totals: Totals = { count: 0, incomeMinor: 0, spendingMinor: 0 };
    for (const r of rows) addToTotals(r, totals);
    return totals;
  };

  it("counts income and spending separately", () => {
    expect(
      fold([
        { kind: "income", amountMinor: 20000 },
        { kind: "expense", amountMinor: 5000 },
      ])
    ).toEqual({ count: 2, incomeMinor: 20000, spendingMinor: 5000 });
  });

  it("attributes only this user's share of a shared expense", () => {
    // The payer's charge moves the whole bill but only their share is spending —
    // matching LedgerTransaction.analyticsMinor.
    expect(
      fold([
        { kind: "expense", amountMinor: 360600, personalShareMinor: 120200 },
      ]).spendingMinor
    ).toBe(120200);
  });

  it("falls back to the full amount when there is no share", () => {
    expect(
      fold([{ kind: "expense", amountMinor: 5000, personalShareMinor: null }])
        .spendingMinor
    ).toBe(5000);
  });

  it("nets a refund against spending instead of counting it as income", () => {
    const t = fold([
      { kind: "expense", amountMinor: 5000 },
      { kind: "refund", amountMinor: 2000 },
    ]);
    expect(t).toEqual({ count: 2, incomeMinor: 0, spendingMinor: 3000 });
  });

  it("counts transfers, adjustments and settlements without any money", () => {
    const t = fold([
      { kind: "transfer", amountMinor: 100000 },
      { kind: "adjustment", amountMinor: 70000 },
      { kind: "settlement", amountMinor: 1080 },
    ]);
    expect(t).toEqual({ count: 3, incomeMinor: 0, spendingMinor: 0 });
  });
});

describe("addToAggregates — the Insights numbers, off the same walk", () => {
  const fold = (rows: Partial<TxnLike>[]) => {
    const agg = emptyAggregates();
    for (const r of rows) addToAggregates(txn(r), agg);
    return agg;
  };

  it("buckets spend by tag, counting only this user's share of a split", () => {
    const agg = fold([
      { tagId: "dine", amountMinor: 5000 },
      { tagId: "dine", amountMinor: 8000, personalShareMinor: 2000 },
      { tagId: "rent", amountMinor: 100000 },
    ]);
    expect(agg.byTag).toEqual({ dine: 7000, rent: 100000 });
  });

  it("files untagged spend under UNCAT rather than dropping it", () => {
    expect(fold([{ tagId: null, amountMinor: 5000 }]).byTag).toEqual({
      [UNCAT]: 5000,
    });
  });

  it("nets a refund off its tag and off the day's spending", () => {
    const agg = fold([
      { tagId: "dine", amountMinor: 5000, date: "2026-07-25" },
      { kind: "refund", tagId: "dine", amountMinor: 2000, date: "2026-07-25" },
    ]);
    expect(agg.byTag).toEqual({ dine: 3000 });
    expect(agg.byDay).toEqual({ "2026-07-25": { i: 0, s: 3000 } });
  });

  it("keys the day flow by date alone, ignoring any time component", () => {
    const agg = fold([
      { kind: "income", amountMinor: 400000, date: "2026-07-01T00:00:00.000" },
      { amountMinor: 5000, date: "2026-07-02" },
    ]);
    expect(agg.byDay).toEqual({
      "2026-07-01": { i: 400000, s: 0 },
      "2026-07-02": { i: 0, s: 5000 },
    });
  });

  it("leaves transfers, settlements and corrections out of every bucket", () => {
    const agg = fold([
      { kind: "transfer", amountMinor: 100000 },
      { kind: "adjustment", amountMinor: 70000 },
      { kind: "settlement", amountMinor: 1080 },
    ]);
    expect(agg).toEqual(emptyAggregates());
  });

  it("keeps the three biggest expenses, ranked by share not face value", () => {
    const agg = fold([
      { id: "a", amountMinor: 1000 },
      { id: "b", amountMinor: 900000, personalShareMinor: 500 },
      { id: "c", amountMinor: 4000 },
      { id: "d", amountMinor: 3000 },
      { id: "e", amountMinor: 2000 },
    ]);
    expect(agg.largest.map((r) => r.id)).toEqual(["c", "d", "e"]);
  });

  it("serializes a row only when it places", () => {
    const agg = emptyAggregates();
    let built = 0;
    for (const minor of [4000, 3000, 2000, 100]) {
      addToAggregates(txn({ amountMinor: minor }), agg, () => {
        built++;
        return { amountMinor: minor };
      });
    }
    expect(built).toBe(3);
  });
});
