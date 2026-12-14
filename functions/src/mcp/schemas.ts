import { DateTime } from "luxon";
import { z } from "zod";

export const READ_SCOPE = "ledger:read";
export const WRITE_SCOPE = "ledger:write";
export const SCOPES = [READ_SCOPE, WRITE_SCOPE];
// Firebase Hosting forwards only this cookie name to Cloud Functions.
export const CONNECTION_COOKIE = "__session";
export const MONEY_LIMIT = 100_000_000_000;
export const idSchema = z.string().min(1).max(128).regex(/^[A-Za-z0-9_-]+$/);
export const daySchema = z.string().regex(/^\d{4}-\d{2}-\d{2}$/).refine(
  value => DateTime.fromISO(value).isValid, "Use a valid YYYY-MM-DD date",
);
export const minorSchema = z.number().int().nonnegative().lt(MONEY_LIMIT);
export const refSchema = z.object({ accountId: idSchema, subAccountId: idSchema }).strict();

export const transactionSchema = z.object({
  kind: z.enum(["expense", "income", "transfer", "refund"]),
  title: z.string().trim().min(1).max(200),
  amountMinor: minorSchema.describe("Integer minor units: INR 450.00 = 45000. Never round or guess."),
  currency: z.string().regex(/^[A-Z]{3}$/).describe("ISO currency code from get_ledger_context.currency, e.g. INR. currencyLabel (e.g. ₹ INR) is for display only."),
  date: daySchema.describe("Effective local date, YYYY-MM-DD. Resolve relative dates before calling."),
  timeZone: z.string().max(100).refine(value => DateTime.now().setZone(value).isValid),
  description: z.string().max(2000).nullable().default(null),
  source: refSchema.nullable().default(null),
  destination: refSchema.nullable().default(null),
  tagId: idSchema.nullable().default(null),
}).strict();
export type TransactionInput = z.infer<typeof transactionSchema>;

export const createSchema = z.object({
  idempotencyKey: idSchema.describe("Unique request ID. Reuse exactly this ID and input when retrying a creation."),
  transaction: transactionSchema,
}).strict();
export const updateSchema = z.object({
  transactionId: idSchema,
  expectedVersion: z.string().regex(/^\d+:\d+$/).describe("version from get_transaction; prevents overwriting a later edit."),
  transaction: transactionSchema,
}).strict();
export const deleteSchema = z.object({
  transactionId: idSchema,
  expectedVersion: z.string().regex(/^\d+:\d+$/),
}).strict();
export const searchSchema = z.object({
  q: z.string().max(200).optional(),
  kind: z.enum(["expense", "income", "transfer", "refund", "adjustment", "settlement", "split"]).optional(),
  accountId: idSchema.optional(),
  tagId: idSchema.optional(),
  from: daySchema.optional(),
  to: daySchema.optional(),
  minMinor: minorSchema.optional(),
  maxMinor: minorSchema.optional(),
  uncategorized: z.boolean().optional(),
  recurring: z.boolean().optional(),
  split: z.boolean().optional(),
  sort: z.enum(["date_desc", "date_asc", "amount_desc", "amount_asc"]).optional(),
  cursor: z.string().max(2000).optional(),
  limit: z.number().int().min(1).max(100).default(50),
}).strict();
export const insightsSchema = searchSchema.omit({ cursor: true, limit: true, sort: true }).extend({
  from: daySchema,
  to: daySchema,
}).strict();

export function validateRange(input: { from?: string; to?: string; minMinor?: number; maxMinor?: number }): void {
  if (input.from && input.to && input.from > input.to) throw new Error("from must be on or before to.");
  if (input.minMinor != null && input.maxMinor != null && input.minMinor > input.maxMinor) {
    throw new Error("minMinor must be at most maxMinor.");
  }
}

export function validateDirections(input: TransactionInput): void {
  const { kind, source, destination } = input;
  if (kind === "expense" && destination) throw new Error("Expenses have only a source account.");
  if (kind === "income" && source) throw new Error("Income has only a destination account.");
  if (kind === "refund" && (!destination || source)) throw new Error("Refunds require only a destination account.");
  if (kind === "transfer") {
    if (!source || !destination) throw new Error("Transfers require source and destination accounts.");
    if (source.accountId === destination.accountId && source.subAccountId === destination.subAccountId) {
      throw new Error("Transfer source and destination must differ.");
    }
  }
}
