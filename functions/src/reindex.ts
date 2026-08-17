/**
 * One-off backfill of the Activity search index over every existing transaction.
 *
 * `indexTransaction` keeps the derived fields current, but a Firestore trigger
 * only ever sees *writes* — rows that predate its deploy have no search tokens
 * until something touches them. This is that one touch, and it belongs here
 * rather than in the app: a backfill is a migration an operator runs once, not a
 * button a user has to know about.
 *
 *   gcloud auth application-default login     # once, as the project owner
 *   npm --prefix functions run reindex
 *
 * Idempotent — rows already correct are skipped, so re-running costs reads and no
 * writes. Run it again whenever the tokenizer changes. Unlike a callable, this
 * covers every user, not just whoever is signed in on a device.
 */
import * as admin from "firebase-admin";

import { derivedFields, derivedUnchanged, TxnLike } from "./search";

/** Documents per query page and per batched commit (Firestore's cap is 500). */
const BATCH = 300;

admin.initializeApp({
  projectId: process.env.GCLOUD_PROJECT ?? "ledger-app-5541fc",
});
const db = admin.firestore();

async function reindexUser(
  uid: string
): Promise<{ scanned: number; updated: number }> {
  const col = db.collection("users").doc(uid).collection("transactions");
  let cursor: admin.firestore.QueryDocumentSnapshot | null = null;
  let scanned = 0;
  let updated = 0;

  for (;;) {
    let q: admin.firestore.Query = col
      .orderBy(admin.firestore.FieldPath.documentId())
      .limit(BATCH);
    if (cursor) q = q.startAfter(cursor);
    const snap = await q.get();
    if (snap.empty) break;

    const batch = db.batch();
    let writes = 0;
    for (const doc of snap.docs) {
      scanned++;
      const data = doc.data() as TxnLike;
      const next = derivedFields(data);
      if (derivedUnchanged(data, next)) continue;
      // Merge, and only the derived fields: nothing the app owns is touched.
      batch.set(doc.ref, next, { merge: true });
      writes++;
    }
    if (writes > 0) await batch.commit();
    updated += writes;

    cursor = snap.docs[snap.docs.length - 1];
    if (snap.size < BATCH) break;
  }
  return { scanned, updated };
}

async function main(): Promise<void> {
  // listDocuments, not get(): subcollections exist under a parent document that
  // was itself never written, and those users would otherwise be skipped.
  const users = await db.collection("users").listDocuments();
  let scanned = 0;
  let updated = 0;
  for (const user of users) {
    const one = await reindexUser(user.id);
    scanned += one.scanned;
    updated += one.updated;
    console.log(`${user.id}  ${one.updated} of ${one.scanned} re-indexed`);
  }
  console.log(
    `\n${users.length} user(s) · ${scanned} transactions · ${updated} written`
  );
}

main().then(
  () => process.exit(0),
  (err) => {
    console.error(err);
    process.exit(1);
  }
);
