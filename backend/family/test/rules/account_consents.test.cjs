'use strict';

const test = require('node:test');
const fs = require('node:fs');
const assert = require('node:assert/strict');
const {createHash} = require('node:crypto');
const {initializeTestEnvironment, assertSucceeds, assertFails} = require('@firebase/rules-unit-testing');
const {doc, setDoc, getDoc, getDocs, collection, deleteDoc, serverTimestamp, Timestamp} = require('firebase/firestore');

let env;
const uid = 'synthetic-consent-owner';
const googleClaims = {email_verified: true, firebase: {sign_in_provider: 'google.com'}};
const at = 1765529000000;
const event = (extra = {}) => ({
  schemaVersion: 1,
  kind: 'family',
  action: 'granted',
  version: 1,
  at: Timestamp.fromMillis(at),
  recordedAt: serverTimestamp(),
  ...extra,
});
const path = (e = event()) =>
  `users/${uid}/consentEvents/${e.kind}-${e.action}-${e.at.toMillis()}${e.revision ? '-' + e.revision : ''}`;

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
test.beforeEach(async () => { await env.clearFirestore(); });

test('the owner adds and reads every confirmation and withdrawal', async () => {
  const db = env.authenticatedContext(uid, googleClaims).firestore();
  const events = [
    ...['family', 'backup', 'ai', 'icons'].flatMap(kind => [
      event({kind}),
      event({kind, action: 'withdrawn', at: Timestamp.fromMillis(at + 1000)}),
    ]),
    event({kind: 'medicalNotice'}),
  ];
  for (const e of events) await assertSucceeds(setDoc(doc(db, path(e)), e));
  // A retried upload of the same event is accepted.
  await assertSucceeds(setDoc(doc(db, path()), event()));
  const all = await assertSucceeds(getDocs(collection(db, `users/${uid}/consentEvents`)));
  assert.equal(all.size, events.length);
});

test('history cannot be changed or deleted by the app', async () => {
  const db = env.authenticatedContext(uid, googleClaims).firestore();
  await assertSucceeds(setDoc(doc(db, path()), event()));
  await assertFails(setDoc(doc(db, path()), event({version: 2})));
  await assertFails(deleteDoc(doc(db, path())));
});

test('ordered consent accepts logical revisions and keeps legacy events readable', async () => {
  const db = env.authenticatedContext(uid, googleClaims).firestore();
  const ordered = event({revision: 2});
  await assertSucceeds(setDoc(doc(db, path()), event()));
  await assertSucceeds(setDoc(doc(db, path(ordered)), ordered));
  await assertSucceeds(setDoc(doc(db, path(ordered)), ordered));
  await assertFails(setDoc(doc(db, path(ordered)), event({revision: 3})));
  const invalid = event({revision: -1});
  await assertFails(setDoc(doc(db, path(invalid)), invalid));
  const all = await assertSucceeds(getDocs(collection(db, `users/${uid}/consentEvents`)));
  assert.equal(all.size, 2);
});

test('a session issued before erasure cannot recreate account documents', async () => {
  const db = env.authenticatedContext(uid, googleClaims).firestore();
  const digest = createHash('sha256').update(uid).digest('hex');
  const fence = `accountDeletionFences/${digest}`;
  const after = event({action: 'withdrawn'});
  const before = doc(db, path());
  const clock = doc(db, `familyChatServerTime/${uid}`);
  await assertSucceeds(setDoc(before, event()));
  await assertSucceeds(setDoc(clock, {at: serverTimestamp()}));
  await env.withSecurityRulesDisabled(async context => {
    const admin = context.firestore();
    await setDoc(doc(admin, fence), {deleteAfter: null});
    await deleteDoc(doc(admin, clock.path));
  });
  await assertFails(setDoc(before, event()));
  await assertFails(setDoc(doc(db, path(after)), after));
  await assertFails(setDoc(clock, {at: serverTimestamp()}));
  await assertFails(deleteDoc(doc(db, fence)));
  await assertFails(getDoc(doc(db, fence)));
});

test('events are validated and private to the owner', async () => {
  const db = env.authenticatedContext(uid, googleClaims).firestore();
  await assertFails(setDoc(doc(db, path()), event({version: 0})));
  await assertFails(setDoc(doc(db, path()), event({recordedAt: Timestamp.fromMillis(1)})));
  await assertFails(setDoc(doc(db, path()), event({note: 'x'})));
  await assertFails(setDoc(doc(db, `users/${uid}/consentEvents/other`), event()));
  const withdrawnNotice = event({kind: 'medicalNotice', action: 'withdrawn'});
  await assertFails(setDoc(doc(db, path(withdrawnNotice)), withdrawnNotice));
  await assertSucceeds(setDoc(doc(db, path()), event()));
  for (const context of [
    env.unauthenticatedContext(),
    env.authenticatedContext('synthetic-other-account', googleClaims),
    env.authenticatedContext(uid, {...googleClaims, email_verified: false}),
  ]) {
    const other = doc(context.firestore(), path());
    await assertFails(getDoc(other));
    await assertFails(setDoc(other, event()));
  }
});
