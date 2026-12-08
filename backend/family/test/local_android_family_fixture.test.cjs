'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const {requireLocalEnvironment, syntheticEmail} = require('./support/seed_local_android_family.cjs');

test('fixture only accepts the fixed localhost endpoints', () => {
  const env = {FIRESTORE_EMULATOR_HOST: '127.0.0.1:8087',
    FIREBASE_AUTH_EMULATOR_HOST: '127.0.0.1:9099'};
  assert.doesNotThrow(() => requireLocalEnvironment(env));
  for (const bad of [{}, {...env, FIRESTORE_EMULATOR_HOST: 'firestore.googleapis.com'},
      {...env, FIREBASE_AUTH_EMULATOR_HOST: 'localhost:9099'},
      {...env, GCLOUD_PROJECT: 'other-project'}]) {
    assert.throws(() => requireLocalEnvironment(bad));
  }
});
test('fixture accepts only reserved synthetic email domains', () => {
  assert.equal(syntheticEmail('child@example.test'), true);
  assert.equal(syntheticEmail('caregiver@example.com'), true);
  assert.equal(syntheticEmail('not-local@gmail.com'), false);
  assert.equal(syntheticEmail('child@example.test.evil.com'), false);
});
