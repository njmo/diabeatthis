'use strict';

const test = require('node:test');
const fs = require('node:fs');
const assert = require('node:assert/strict');
const {initializeTestEnvironment, assertSucceeds, assertFails} = require('@firebase/rules-unit-testing');
const {doc, setDoc, getDoc, deleteDoc, serverTimestamp, Timestamp} = require('firebase/firestore');

let env;
const uid = 'synthetic-consent-owner';
const googleClaims = {email_verified: true, firebase: {sign_in_provider: 'google.com'}};
const record = (extra = {}) => ({
  schemaVersion: 1,
  version: 1,
  grantedAt: Timestamp.fromMillis(1765529000000),
  withdrawnAt: null,
  recordedAt: serverTimestamp(),
  ...extra,
});

test.before(async () => {
  env = await initializeTestEnvironment({
    projectId: 'demo-diabeatthis-family',
    firestore: {
      host: '127.0.0.1',
      port: Number(process.env.FIRESTORE_EMULATOR_HOST?.split(':').at(-1) ?? 8087),
      rules: fs.readFileSync('firestore.rules', 'utf8'),
    },
  });
});
test.after(async () => { await env?.cleanup(); });

test('the owner records, reads and withdraws each confirmation', async () => {
  const db = env.authenticatedContext(uid, googleClaims).firestore();
  for (const kind of ['family', 'backup', 'ai', 'icons', 'medicalNotice']) {
    const ref = doc(db, `users/${uid}/consents/${kind}`);
    await assertSucceeds(setDoc(ref, record()));
    assert.equal((await assertSucceeds(getDoc(ref))).data().version, 1);
    await assertSucceeds(setDoc(ref, record({withdrawnAt: Timestamp.fromMillis(1765530000000)})));
    await assertSucceeds(deleteDoc(ref));
  }
});

test('records are validated and private to the owner', async () => {
  const db = env.authenticatedContext(uid, googleClaims).firestore();
  const ref = doc(db, `users/${uid}/consents/family`);
  await assertFails(setDoc(doc(db, `users/${uid}/consents/other`), record()));
  await assertFails(setDoc(ref, record({version: 0})));
  await assertFails(setDoc(ref, record({grantedAt: 'today'})));
  await assertFails(setDoc(ref, record({recordedAt: Timestamp.fromMillis(1)})));
  await assertFails(setDoc(ref, record({note: 'x'})));
  await assertSucceeds(setDoc(ref, record()));
  for (const context of [
    env.unauthenticatedContext(),
    env.authenticatedContext('synthetic-other-account', googleClaims),
    env.authenticatedContext(uid, {...googleClaims, email_verified: false}),
  ]) {
    const other = doc(context.firestore(), `users/${uid}/consents/family`);
    await assertFails(getDoc(other));
    await assertFails(setDoc(other, record()));
  }
});
