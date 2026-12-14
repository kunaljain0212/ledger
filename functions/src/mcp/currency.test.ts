import { currencyCode, currencyMetadata } from "./currency";
import { transactionSchema } from "./schemas";

test.each([
  ["₹ INR", "INR"], ["INR", "INR"], ["  ₹\u00a0inr  ", "INR"],
  ["$ USD", "USD"], ["€ EUR", "EUR"], ["£ GBP", "GBP"],
  ["AED", "AED"], ["S$ SGD", "SGD"], ["C$ CAD", "CAD"], ["A$ AUD", "AUD"],
])("normalizes stored %s to %s", (label, code) => {
  expect(currencyCode(label)).toBe(code);
  expect(currencyMetadata(label)).toEqual({ currency: code, currencyLabel: label });
});
test("missing legacy fields inherit a known code without changing a real different currency", () => {
  expect(currencyCode(undefined)).toBe("INR");
  expect(currencyCode(null, "USD")).toBe("USD");
  expect(currencyCode("$ USD", "INR")).toBe("USD");
});
test.each(["₹", "", "rupees", 123, {}])("invalid stored values are rejected instead of silently becoming INR: %j", raw => {
  expect(() => currencyCode(raw)).toThrow("Stored currency is invalid");
});
test("the write contract still requires an ISO code, not a display label", () => {
  expect(transactionSchema.shape.currency.safeParse("₹ INR").success).toBe(false);
  expect(transactionSchema.shape.currency.parse("INR")).toBe("INR");
});
