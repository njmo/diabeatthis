'use strict';

const test = require('node:test');
const fs = require('node:fs');
const assert = require('node:assert/strict');
const {initializeTestEnvironment, assertSucceeds, assertFails} = require('@firebase/rules-unit-testing');
const {doc, setDoc, getDoc, updateDoc, deleteDoc} = require('firebase/firestore');

let env;
const uid = 'synthetic-settings-owner';
const googleClaims = {email_verified: true, firebase: {sign_in_provider: 'google.com'}};
const path = `users/${uid}/settings/current`;
const valid = {
  schemaVersion: 1,
  language: 'system',
  theme: 'system',
  residenceCountry: null,
};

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

test('settings owner can create, read, update and delete settings', async () => {
  const ref = doc(env.authenticatedContext(uid, googleClaims).firestore(), path);
  await assertSucceeds(setDoc(ref, valid));
  assert.deepEqual((await assertSucceeds(getDoc(ref))).data(), valid);
  for (const language of ['system', 'pl', 'en']) {
    for (const theme of ['system', 'light', 'dark']) {
      await assertSucceeds(updateDoc(ref, {language, theme, residenceCountry: 'PL'}));
    }
  }
  await assertSucceeds(updateDoc(ref, {residenceCountry: null}));
  await assertSucceeds(deleteDoc(ref));
});

test('settings require the authenticated owner', async () => {
  const owner = doc(env.authenticatedContext(uid, googleClaims).firestore(), path);
  await assertSucceeds(setDoc(owner, valid));
  for (const context of [
    env.unauthenticatedContext(),
    env.authenticatedContext('synthetic-other-account', googleClaims),
    env.authenticatedContext(uid),
    env.authenticatedContext(uid, {...googleClaims, email_verified: false}),
  ]) {
    const ref = doc(context.firestore(), path);
    await assertFails(getDoc(ref));
    await assertFails(setDoc(ref, valid));
    await assertFails(deleteDoc(ref));
  }
});

test('settings document requires exactly the documented schema', async () => {
  const ref = doc(env.authenticatedContext(uid, googleClaims).firestore(), path);
  await assertSucceeds(setDoc(ref, valid));
  const invalid = [
    {...valid, extra: true},
    {...valid, schemaVersion: 2},
    {...valid, schemaVersion: '1'},
    {...valid, language: 'other'},
    {...valid, theme: 'other'},
    {...valid, residenceCountry: 'pl'},
    {...valid, residenceCountry: 'POL'},
    {...valid, residenceCountry: 42},
  ];
  for (const key of Object.keys(valid)) {
    const missing = {...valid};
    delete missing[key];
    invalid.push(missing);
  }
  for (const value of invalid) {
    await assertFails(setDoc(ref, value));
  }
  await assertFails(updateDoc(ref, {extra: true}));
  assert.deepEqual((await assertSucceeds(getDoc(ref))).data(), valid);
});

test('portable synchronization settings are private and contain no credentials', async () => {
  const syncPath = `users/${uid}/settings/synchronization`;
  const owner = doc(env.authenticatedContext(uid, googleClaims).firestore(), syncPath);
  const config = {schemaVersion: 1, nightscoutUrl: 'https://nightscout.example.test',
    bgSource: 'xdrip', treatmentsSource: 'aaps', pumpStatusSource: 'cloud',
    historySource: 'local_on_mobile', mirrorToLocal: true};
  await assertSucceeds(setDoc(owner, config));
  assert.deepEqual((await assertSucceeds(getDoc(owner))).data(), config);
  for (const context of [env.unauthenticatedContext(), env.authenticatedContext('other', googleClaims),
    env.authenticatedContext(uid), env.authenticatedContext(uid, {...googleClaims, email_verified: false})]) {
    const ref = doc(context.firestore(), syncPath);
    await assertFails(getDoc(ref));
    await assertFails(setDoc(ref, config));
  }
  for (const invalid of [
    {...config, nightscoutToken: 'synthetic'},
    {...config, nightscoutUrl: 'https://example.test/?token=synthetic'},
    {...config, nightscoutUrl: 'https://example.test/path'},
    {...config, nightscoutUrl: 'https://user@example.test'},
    {...config, nightscoutUrl: 'https://example.test/#secret'},
    {...config, bgSource: 'unknown'},
    {...config, mirrorToLocal: 'true'},
  ]) await assertFails(setDoc(owner, invalid));
  await assertSucceeds(updateDoc(owner, {nightscoutUrl: null}));
  await assertSucceeds(deleteDoc(owner));
});
