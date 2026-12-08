'use strict';

const assert = require('node:assert/strict');
const {readFileSync} = require('node:fs');
const {resolve} = require('node:path');
const test = require('node:test');
const {deleteApp, initializeApp} = require('firebase-admin/app');
const {getFirestore} = require('firebase-admin/firestore');
const {assertFails, assertSucceeds, initializeTestEnvironment} = require('@firebase/rules-unit-testing');
const {
  collection,
  deleteDoc,
  doc,
  documentId,
  getDoc,
  getDocs,
  limit,
  orderBy,
  query,
  runTransaction,
  serverTimestamp,
  setDoc,
  updateDoc,
  where,
  writeBatch,
} = require('firebase/firestore');
const {createFamilyService} = require('../../common/family_service.cjs');
const {cleanupRetiredMirror} = require('../../common/retired_mirror_cleanup.cjs');

process.env.PAIRING_HMAC_KEY = 'child-source-reset-test-secret';

test('child reset retires previous source and preserves sharing consent', async () => {
  const projectId = `demo-child-reset-${process.pid}`;
  const environment = await initializeTestEnvironment({
    projectId,
    firestore: {rules: readFileSync(resolve(__dirname, '../../firestore.rules'), 'utf8')},
  });
  const claims = {firebase: {sign_in_provider: 'google.com'}, email_verified: true};
  const admin = initializeApp({projectId}, projectId);
  const store = getFirestore(admin);
  const service = createFamilyService({
    store,
    auth: {
      getUser: async uid => ({
        emailVerified: true,
        providerData: [{providerId: 'google.com', displayName: uid}],
      }),
    },
  });

  const sourceId = 'a'.repeat(32);
  const publisherEpoch = 'b'.repeat(32);
  const nextId = 'c'.repeat(32);
  const newLease = '2'.repeat(32);
  const laterId = 'd'.repeat(32);

  try {
    const invite = await service.createInvite('child', {});
    const familyId = (await store.doc('users/child/family/current').get()).data().familyId;
    const family = `families/${familyId}`;
    const controlPath = `${family}/typedMirrorControls/${sourceId}`;
    const deleteProofPath = `${family}/typedMirrorDeleteProofs/${sourceId}`;
    const entries = `${family}/entries/data`;
    const portionPath = `${entries}/portions/1`;
    const draftPath = `${entries}/activities/draft_98765432109876543210`;

    await service.requestJoin('parent', {inviteId: invite.id, token: invite.token});
    await service.createInvite('outsider', {});
    await service.decide('child', {
      inviteId: invite.id,
      approve: true,
      mirrorConsent: {sourceId, consentRevision: 1, publisherEpoch},
    });

    const child = environment.authenticatedContext('child', claims).firestore();
    const parent = environment.authenticatedContext('parent', claims).firestore();
    const outsider = environment.authenticatedContext('outsider', claims).firestore();

    const portionRecord = {
      kind: 'portions',
      id: '1',
      sourceId,
      consentRevision: 1,
      publisherEpoch,
      deleted: false,
      payload: {id: 1, name: 'Spoon', unit_hint: 'unit'},
    };
    await assertSucceeds(setDoc(doc(child, portionPath), portionRecord));


    await assertSucceeds(getDoc(doc(parent, portionPath)));
    const sourcePath = `${family}/mirror/source`;
    const nextPath = `${family}/typedMirrorControls/${nextId}`;
    const replacementGrant = {
      sourceId: nextId, previousSourceId: sourceId, consentRevision: 1,
      publisherEpoch, enabled: true, deviceLease: newLease, leaseCounter: 1,
    };
    const rotate = async (db, grant = replacementGrant) => runTransaction(db, async transaction => {
      await transaction.get(doc(db, sourcePath));
      await transaction.get(doc(db, controlPath));
      transaction.set(doc(db, sourcePath), {ownerUid: 'child', sourceId: nextId, sequence: 0});
      transaction.set(doc(db, nextPath), grant);
    });
    await assertFails(rotate(parent));
    await assertFails(rotate(outsider));
    await assertFails(updateDoc(doc(child, sourcePath), {sourceId: nextId}));
    await assertFails(setDoc(doc(child, nextPath), replacementGrant));
    await assertFails(rotate(child, {...replacementGrant, enabled: false}));
    await assertSucceeds(rotate(child));
    await assertFails(getDoc(doc(parent, portionPath)));
    await assertFails(getDoc(doc(child, controlPath)));
    assert.equal((await store.doc(portionPath).get()).exists, true);
    assert.equal((await store.doc(sourcePath).get()).data().sourceId, nextId);
    await assertFails(setDoc(doc(child, portionPath), portionRecord));
    // Normal reset-generation tombstones use a scoped atomic delete without
    // reading the retired payload. The retired document remains unreadable.
    const proofPath = `${family}/typedMirrorDeleteProofs/${nextId}`;
    const removeRetired = writeBatch(child);
    removeRetired.set(doc(child, proofPath), {
      recordId: '1', kind: 'portions', consentRevision: 1,
      publisherEpoch, deviceLease: newLease, committedAt: serverTimestamp(),
    });
    removeRetired.delete(doc(child, portionPath));
    await assertSucceeds(removeRetired.commit());
    assert.equal((await store.doc(portionPath).get()).exists, false);
    await assertSucceeds(setDoc(doc(child, portionPath), {
      ...portionRecord, sourceId: nextId, deviceLease: newLease,
    }));
    await assertSucceeds(getDoc(doc(parent, portionPath)));
    // Maintenance removes only obsolete source payloads, including rows not
    // republished by the new generation, and is safe to retry.
    const retiredPath = `${entries}/portions/2`;
    await store.doc(retiredPath).set({...portionRecord, id: '2', payload: {...portionRecord.payload, id: 2}});
    const seedRetired = store.batch();
    for (let i = 10; i < 215; i++) {
      seedRetired.set(store.doc(`${entries}/portions/${i}`), {...portionRecord, id: String(i), payload: {...portionRecord.payload, id: i}});
    }
    await seedRetired.commit();
    const cleanup = () => cleanupRetiredMirror({store, familyId,
      before: {ownerUid: 'child', sourceId}, after: {ownerUid: 'child', sourceId: nextId}});
    await cleanup();
    await cleanup();
    assert.equal((await store.doc(retiredPath).get()).exists, false);
    assert.equal((await store.collection(`${entries}/portions`).where('sourceId', '==', sourceId).get()).size, 0);
    assert.equal((await store.doc(portionPath).get()).data().sourceId, nextId);
    assert.equal((await store.doc(controlPath).get()).exists, true);
    // A disabled publication remains disabled in the next generation.
    await assertSucceeds(updateDoc(doc(child, nextPath), {enabled: false, consentRevision: 2, leaseCounter: 2}));
    const disableRotation = writeBatch(child);
    disableRotation.set(doc(child, sourcePath), {ownerUid: 'child', sourceId: laterId, sequence: 0});
    disableRotation.set(doc(child, `${family}/typedMirrorControls/${laterId}`), {
      ...replacementGrant, sourceId: laterId, previousSourceId: nextId,
      enabled: false, consentRevision: 2, deviceLease: '3'.repeat(32),
    });
    await assertSucceeds(disableRotation.commit());
    await assertFails(getDoc(doc(parent, portionPath)));
    await assertFails(setDoc(doc(child, portionPath), {
      ...portionRecord, sourceId: laterId, consentRevision: 2, deviceLease: '3'.repeat(32),
    }));
    assert.equal((await store.doc('users/child/family/current').get()).data().familyId, familyId);
    assert.equal((await store.doc('users/parent/family/current').get()).data().familyId, familyId);
  } finally {
    await environment.cleanup();
    await deleteApp(admin);
  }
});
