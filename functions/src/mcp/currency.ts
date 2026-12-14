/** Older Ledger builds stored display labels such as "₹ INR" instead of ISO codes. */
export function currencyCode(raw: unknown, fallback = "INR"): string {
  if (raw == null) return fallback;
  if (typeof raw !== "string") throw new Error("Stored currency is invalid. Check the currency in Ledger.");
  const code = raw.trim().split(/\s+/).pop()!.toUpperCase();
  if (!/^[A-Z]{3}$/.test(code)) throw new Error("Stored currency is invalid. Check the currency in Ledger.");
  return code;
}

/** Keep the original label available to agents without treating it as a write code. */
export function currencyMetadata(raw: unknown, fallback = "INR") {
  const currency = currencyCode(raw, fallback);
  return { currency, currencyLabel: typeof raw === "string" ? raw : currency };
}
