import { transactionSchema, validateDirections, searchSchema, validateRange } from "./schemas";
import { connectPage } from "./connect_page";

const valid = { kind: "expense", title: "Lunch", amountMinor: 45000, currency: "INR", date: "2026-12-02", timeZone: "Asia/Kolkata" };

test.each([450.25, -1, 100_000_000_000, Infinity, NaN])("rejects invalid minor amount %s", amountMinor => {
  expect(transactionSchema.safeParse({ ...valid, amountMinor }).success).toBe(false);
});
test.each(["2026-02-30", "2026-13-01", "2026-12-02T12:00:00Z"])("rejects invalid local date %s", date => {
  expect(transactionSchema.safeParse({ ...valid, date }).success).toBe(false);
});
test("rejects paths, unknown fields, unsupported kinds and invalid zones", () => {
  for (const input of [
    { ...valid, source: { accountId: "../other-user", subAccountId: "s" } },
    { ...valid, uid: "someone-else" }, { ...valid, kind: "settlement" },
    { ...valid, timeZone: "Not/AZone" },
  ]) expect(transactionSchema.safeParse(input).success).toBe(false);
});
test("allows account-less expenses/income as the app does", () => {
  expect(() => validateDirections(transactionSchema.parse(valid))).not.toThrow();
  expect(() => validateDirections(transactionSchema.parse({ ...valid, kind: "income" }))).not.toThrow();
});
test("requires transfer endpoints and rejects a transfer to itself", () => {
  const ref = { accountId: "a", subAccountId: "s" };
  expect(() => validateDirections(transactionSchema.parse({ ...valid, kind: "transfer" }))).toThrow("require");
  expect(() => validateDirections(transactionSchema.parse({ ...valid, kind: "transfer", source: ref, destination: ref }))).toThrow("differ");
});
test("rejects inverted query ranges and caps page size", () => {
  expect(() => validateRange({ from: "2026-12-03", to: "2026-12-02" })).toThrow();
  expect(() => validateRange({ minMinor: 2, maxMinor: 1 })).toThrow();
  expect(searchSchema.safeParse({ limit: 101 }).success).toBe(false);
});
test("escapes untrusted client metadata in consent HTML and uses a CSP nonce", () => {
  const page = connectPage({ apiKey: "public", appId: "app", projectId: "demo", authDomain: "demo.firebaseapp.com" }, "request", '<script>alert("x")</script>', "https://example.com/callback", true);
  expect(page.html).not.toContain('<script>alert("x")</script>');
  expect(page.html).toContain("&lt;script&gt;");
  expect(page.csp).toContain("frame-ancestors 'none'");
  expect(page.csp).toMatch(/script-src 'nonce-/);
  expect(page.html).toContain("inMemoryPersistence");
  expect(page.html).toContain('type="checkbox" id="write">');
});
