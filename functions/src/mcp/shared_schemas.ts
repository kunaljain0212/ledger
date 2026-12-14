import { z } from "zod";
import { idSchema, transactionSchema, minorSchema, refSchema } from "./schemas";

const includeSelf = z.boolean().default(true).describe("False only if you paid entirely for your friend and have no share.");
const weight = z.number().int().min(1).max(999);
export const sharedExpenseSchema = z.object({
  idempotencyKey: idSchema,
  connectionId: z.string().min(1).max(512).regex(/^[^/]+$/).refine(value => value !== "." && value !== "..")
    .describe("An active connectionId returned by list_friends. Never invent it."),
  ...transactionSchema.pick({ title: true, currency: true, date: true, timeZone: true, tagId: true }).shape,
  totalMinor: minorSchema.refine(value => value > 0),
  payerAccount: refSchema.describe("Your own account/sub-account that paid the full bill. You are the payer."),
  split: z.discriminatedUnion("method", [
    z.object({ method: z.literal("equal"), includeSelf }).strict(),
    z.object({ method: z.literal("exact"), includeSelf, selfMinor: minorSchema, friendMinor: minorSchema }).strict(),
    z.object({ method: z.literal("ratio"), includeSelf, selfWeight: weight, friendWeight: weight }).strict(),
  ]),
}).strict();
export type SharedExpenseInput = z.infer<typeof sharedExpenseSchema>;

/** Matches Dart computeShares: integer floor division, remainder to payer (else friend). */
export function splitShares(total: number, split: SharedExpenseInput["split"], uid: string, friendUid: string) {
  let selfMinor = 0;
  let friendMinor = total;
  if (split.method === "exact") {
    if (split.selfMinor + split.friendMinor !== total) throw new Error("Exact shares must add up to the full bill.");
    if (!split.includeSelf && split.selfMinor !== 0) throw new Error("Your share must be zero when you are excluded.");
    selfMinor = split.selfMinor;
    friendMinor = split.friendMinor;
  } else if (split.includeSelf) {
    const selfWeight = split.method === "ratio" ? split.selfWeight : 1;
    const friendWeight = split.method === "ratio" ? split.friendWeight : 1;
    friendMinor = Number(BigInt(total) * BigInt(friendWeight) / BigInt(selfWeight + friendWeight));
    selfMinor = total - friendMinor;
  }
  if (friendMinor <= 0) throw new Error("Your friend's share must be positive.");
  return [
    ...(split.includeSelf ? [{ uid, amountMinor: selfMinor, weight: split.method === "ratio" ? split.selfWeight : 1, state: "confirmed" }] : []),
    { uid: friendUid, amountMinor: friendMinor, weight: split.method === "ratio" ? split.friendWeight : 1, state: "confirmed" },
  ];
}
