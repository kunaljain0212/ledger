// Security-rules test for the Release 2 shared collections. Runs against the
// Firestore emulator via `firebase emulators:exec`. Three accounts: two members
// of a connection (asha, rohan) and a non-member (mallory). Verifies the
// cross-account boundary: members can read/write their shared docs; a
// non-member can do nothing; invitations are visible to the sender and the
// addressed email only.
const fs = require('fs');
const path = require('path');
const {
  initializeTestEnvironment,
  assertSucceeds,
  assertFails,
} = require('@firebase/rules-unit-testing');
const {
  doc, getDoc, setDoc, updateDoc, addDoc, collection,
} = require('firebase/firestore');

let passed = 0, failed = 0;
async function check(name, promise) {
  try {
    await promise;
    console.log(`  PASS  ${name}`);
    passed++;
  } catch (e) {
    console.log(`  FAIL  ${name} — ${e.message}`);
    failed++;
  }
}

(async () => {
  const testEnv = await initializeTestEnvironment({
    projectId: 'ledger-rules-test',
    firestore: {
      rules: fs.readFileSync(path.join(__dirname, '..', 'firestore.rules'), 'utf8'),
      host: '127.0.0.1',
      port: 8080,
    },
  });

  const asha = testEnv.authenticatedContext('asha', { email: 'asha@x.com' }).firestore();
  const rohan = testEnv.authenticatedContext('rohan', { email: 'rohan@x.com' }).firestore();
  const mallory = testEnv.authenticatedContext('mallory', { email: 'm@x.com' }).firestore();

  const members = ['asha', 'rohan'];

  // Seed docs with rules disabled so read/deny tests have targets.
  await testEnv.withSecurityRulesDisabled(async (ctx) => {
    const db = ctx.firestore();
    await setDoc(doc(db, 'connections/asha_rohan'),
      { memberUids: members, state: 'active', profiles: {} });
    await setDoc(doc(db, 'sharedExpenses/e1'),
      { memberUids: members, creatorId: 'asha', totalMinor: 13000, currency: 'INR' });
    await setDoc(doc(db, 'settlements/s1'),
      { memberUids: members, fromUid: 'rohan', toUid: 'asha', amountMinor: 3000 });
    await setDoc(doc(db, 'invitations/i1'),
      { fromUid: 'asha', toEmailLower: 'rohan@x.com', status: 'pending' });
  });

  console.log('Invitations');
  await check('sender can create their own invitation',
    assertSucceeds(addDoc(collection(asha, 'invitations'),
      { fromUid: 'asha', toEmailLower: 'x@y.com', status: 'pending' })));
  await check('cannot forge an invitation as someone else',
    assertFails(addDoc(collection(rohan, 'invitations'),
      { fromUid: 'asha', toEmailLower: 'x@y.com', status: 'pending' })));
  await check('addressed recipient can read the invitation',
    assertSucceeds(getDoc(doc(rohan, 'invitations/i1'))));
  await check('sender can read their own invitation',
    assertSucceeds(getDoc(doc(asha, 'invitations/i1'))));
  await check('unrelated user cannot read the invitation',
    assertFails(getDoc(doc(mallory, 'invitations/i1'))));

  console.log('Connections');
  await check('member can create the connection',
    assertSucceeds(setDoc(doc(rohan, 'connections/asha_rohan'),
      { memberUids: members, state: 'active', profiles: {} })));
  await check('non-member cannot create the connection',
    assertFails(setDoc(doc(mallory, 'connections/asha_rohan'),
      { memberUids: members, state: 'active', profiles: {} })));
  await check('member can read the connection',
    assertSucceeds(getDoc(doc(asha, 'connections/asha_rohan'))));
  await check('non-member cannot read the connection',
    assertFails(getDoc(doc(mallory, 'connections/asha_rohan'))));

  console.log('Shared expenses');
  await check('creator can create a shared expense',
    assertSucceeds(setDoc(doc(asha, 'sharedExpenses/e2'),
      { memberUids: members, creatorId: 'asha', totalMinor: 5000, currency: 'INR' })));
  await check('cannot create an expense with someone else as creator',
    assertFails(setDoc(doc(rohan, 'sharedExpenses/e3'),
      { memberUids: members, creatorId: 'asha', totalMinor: 5000, currency: 'INR' })));
  await check('non-member cannot create an expense referencing others',
    assertFails(setDoc(doc(mallory, 'sharedExpenses/e4'),
      { memberUids: members, creatorId: 'mallory', totalMinor: 5000, currency: 'INR' })));
  await check('participant can update (dispute) a shared expense',
    assertSucceeds(updateDoc(doc(rohan, 'sharedExpenses/e1'),
      { shares: [{ uid: 'rohan', amountMinor: 3000, state: 'disputed' }] })));
  await check('non-member cannot read a shared expense',
    assertFails(getDoc(doc(mallory, 'sharedExpenses/e1'))));

  console.log('Settlements');
  await check('a party can create a settlement',
    assertSucceeds(setDoc(doc(rohan, 'settlements/s2'),
      { memberUids: members, fromUid: 'rohan', toUid: 'asha', amountMinor: 3000 })));
  await check('non-member cannot create a settlement',
    assertFails(setDoc(doc(mallory, 'settlements/s3'),
      { memberUids: members, fromUid: 'rohan', toUid: 'asha', amountMinor: 3000 })));
  await check('counterparty can confirm (update) a settlement',
    assertSucceeds(updateDoc(doc(asha, 'settlements/s1'), { state: 'confirmed' })));
  await check('non-member cannot read a settlement',
    assertFails(getDoc(doc(mallory, 'settlements/s1'))));

  console.log('Personal ledger isolation (regression)');
  await testEnv.withSecurityRulesDisabled(async (ctx) => {
    await setDoc(doc(ctx.firestore(), 'users/rohan/transactions/t1'),
      { kind: 'expense', amountMinor: 100, title: 'x' });
  });
  await check("cannot read another user's transaction",
    assertFails(getDoc(doc(asha, 'users/rohan/transactions/t1'))));
  // Regression: settlement reconcile writes a `settlement`-kind txn into the
  // owner's own ledger. This was denied until 'settlement' was whitelisted.
  await check('owner can write a settlement-kind transaction',
    assertSucceeds(setDoc(doc(rohan, 'users/rohan/transactions/t_settle'),
      { kind: 'settlement', amountMinor: 300, title: 'Settlement' })));

  await testEnv.cleanup();
  console.log(`\n${passed} passed, ${failed} failed`);
  process.exit(failed === 0 ? 0 : 1);
})();
