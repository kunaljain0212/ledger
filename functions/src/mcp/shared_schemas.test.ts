import { sharedExpenseSchema, splitShares } from "./shared_schemas";

test("equal splits put the entire rounding remainder on the payer", () => {
  expect(splitShares(10001, { method: "equal", includeSelf: true }, "me", "friend").map(s => s.amountMinor)).toEqual([5001, 5000]);
});
test("ratio splits use exact integer arithmetic and payer rounding", () => {
  expect(splitShares(10001, { method: "ratio", includeSelf: true, selfWeight: 2, friendWeight: 1 }, "me", "friend").map(s => s.amountMinor)).toEqual([6668, 3333]);
  expect(splitShares(99_999_999_999, { method: "ratio", includeSelf: true, selfWeight: 999, friendWeight: 998 }, "me", "friend").reduce((sum, s) => sum + s.amountMinor, 0)).toBe(99_999_999_999);
});
test("exact shares must sum to the total and cannot assign a share to an excluded payer", () => {
  expect(() => splitShares(100, { method: "exact", includeSelf: true, selfMinor: 50, friendMinor: 40 }, "me", "friend")).toThrow("add up");
  expect(() => splitShares(100, { method: "exact", includeSelf: false, selfMinor: 50, friendMinor: 50 }, "me", "friend")).toThrow("excluded");
  expect(splitShares(100, { method: "exact", includeSelf: true, selfMinor: 0, friendMinor: 100 }, "me", "friend").map(s => s.amountMinor)).toEqual([0, 100]);
});
test("excluding the payer assigns the bill to the friend", () => {
  expect(splitShares(101, { method: "equal", includeSelf: false }, "me", "friend")).toEqual([{ uid: "friend", amountMinor: 101, weight: 1, state: "confirmed" }]);
});
test("a friend's zero share is rejected as in the app", () => {
  expect(() => splitShares(1, { method: "equal", includeSelf: true }, "me", "friend")).toThrow("positive");
});
test("shared payload cannot select another payer or inject share states or document paths", () => {
  const valid = {
    idempotencyKey: "split", connectionId: "connection", title: "Dinner", totalMinor: 10000,
    currency: "INR", date: "2026-12-02", timeZone: "Asia/Kolkata", payerAccount: { accountId: "bank", subAccountId: "savings" },
    split: { method: "equal" },
  };
  expect(sharedExpenseSchema.parse(valid).split.includeSelf).toBe(true);
  for (const input of [
    { ...valid, creatorId: "someone-else" }, { ...valid, connectionId: "../other" },
    { ...valid, split: { method: "exact", selfMinor: -1, friendMinor: 10001 } },
    { ...valid, split: { method: "ratio", selfWeight: 0, friendWeight: 1 } },
    { ...valid, split: { method: "equal", state: "disputed" } },
  ]) expect(sharedExpenseSchema.safeParse(input).success).toBe(false);
});
