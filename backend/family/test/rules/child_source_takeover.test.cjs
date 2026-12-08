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
  getCountFromServer,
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

process.env.PAIRING_HMAC_KEY = 'child-source-takeover-test-secret';

test('child source takeover enforces deviceLease and allows restore reads when disabled', async () => {
  const projectId = `demo-child-takeover-${process.pid}`;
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
  const lease2 = '2'.repeat(32);
  const lease3 = '3'.repeat(32);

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

    // 1. Child can list own records when enabled: true and enabled: false; parent is denied when enabled: false.
    const listChildPortions = db => getDocs(query(
      collection(db, `${entries}/portions`),
      where('kind', '==', 'portions'),
      where('sourceId', '==', sourceId),
      where('deleted', '==', false),
      orderBy(documentId()),
      limit(200),
    ));
    const listParentPortions = () => getDocs(query(
      collection(parent, `${entries}/portions`),
      where('kind', '==', 'portions'),
      where('sourceId', '==', sourceId),
      where('consentRevision', '==', 2),
      where('deleted', '==', false),
      orderBy(documentId()),
      limit(200),
    ));

    assert.equal((await assertSucceeds(listChildPortions(child))).size, 1);

    await assertSucceeds(updateDoc(doc(child, controlPath), {enabled: false, consentRevision: 2}));
    assert.equal((await assertSucceeds(listChildPortions(child))).size, 1);
    await assertSucceeds(getDoc(doc(child, portionPath)));
    await assertFails(listParentPortions());
    await assertFails(getDoc(doc(parent, portionPath)));

    // 5. Outsider and parent are denied on takeover.
    await assertFails(updateDoc(doc(outsider, controlPath), {
      deviceLease: lease2,
      leaseCounter: 1,
      executorAssignment: 1,
      enabled: true,
      consentRevision: 3,
    }));
    await assertFails(updateDoc(doc(parent, controlPath), {
      deviceLease: lease2,
      leaseCounter: 1,
      executorAssignment: 1,
      enabled: true,
      consentRevision: 3,
    }));

    // 2a. Atomic takeover on grant without prior deviceLease (enabled was false -> consentRevision increments to 3).
    await assertSucceeds(updateDoc(doc(child, controlPath), {
      deviceLease: lease2,
      leaseCounter: 1,
      executorAssignment: 1,
      enabled: true,
      consentRevision: 3,
    }));

    // Caregiver creates a draft for the child to bind.
    const caregiverDraft = {
      id: null,
      authorUid: 'parent',
      sourceId,
      consentRevision: 3,
      kind: 'activities',
      payload: {
        activity: {name: 'Walk', percentagePre: 90, percentagePost: 90, durationMinutes: 30},
      },
    };
    await assertSucceeds(setDoc(doc(parent, draftPath), caregiverDraft));

    // 3a. Old phone (without deviceLease / leaseCounter) is denied after takeover.
    await assertFails(setDoc(doc(child, `${entries}/portions/2`), {
      ...portionRecord,
      id: '2',
      consentRevision: 3,
      executorAssignment: 1,
      payload: {id: 2, name: 'Cup', unit_hint: 'unit'},
    }));
    await assertFails(updateDoc(doc(child, controlPath), {enabled: false, consentRevision: 4}));
    await assertFails(updateDoc(doc(child, controlPath), {executorAssignment: 2}));
    await assertFails(updateDoc(doc(child, draftPath), {id: 1}));

    const oldDeleteWithoutLease = writeBatch(child);
    oldDeleteWithoutLease.set(doc(child, deleteProofPath), {
      kind: 'portions',
      recordId: '1',
      consentRevision: 3,
      publisherEpoch,
      executorAssignment: 1,
      committedAt: serverTimestamp(),
    });
    oldDeleteWithoutLease.delete(doc(child, portionPath));
    await assertFails(oldDeleteWithoutLease.commit());

    // 2b. Second takeover to a 3rd phone (lease3).
    await assertSucceeds(updateDoc(doc(child, controlPath), {
      deviceLease: lease3,
      leaseCounter: 2,
      executorAssignment: 2,
      retiredDeviceLeases: [lease2],
    }));

    // 3b. Previous phone (with stale deviceLease: lease2) is denied on all writes.
    await assertFails(setDoc(doc(child, `${entries}/portions/2`), {
      ...portionRecord,
      id: '2',
      consentRevision: 3,
      executorAssignment: 2,
      deviceLease: lease2,
      payload: {id: 2, name: 'Cup', unit_hint: 'unit'},
    }));
    await assertFails(updateDoc(doc(child, controlPath), {
      deviceLease: lease2,
      leaseCounter: 3,
      enabled: false,
      consentRevision: 4,
    }));
    await assertFails(updateDoc(doc(child, controlPath), {
      deviceLease: lease2,
      leaseCounter: 3,
      executorAssignment: 3,
    }));
    await assertFails(updateDoc(doc(child, draftPath), {id: 1, deviceLease: lease2}));

    const staleDeleteBatch = writeBatch(child);
    staleDeleteBatch.set(doc(child, deleteProofPath), {
      kind: 'portions',
      recordId: '1',
      consentRevision: 3,
      publisherEpoch,
      executorAssignment: 2,
      deviceLease: lease2,
      committedAt: serverTimestamp(),
    });
    staleDeleteBatch.delete(doc(child, portionPath));
    await assertFails(staleDeleteBatch.commit());

    // 4. New phone (lease3) publishes, updates, deletes records, and binds caregiver drafts.
    const newRecordPath = `${entries}/portions/2`;
    const newRecord = {
      ...portionRecord,
      id: '2',
      consentRevision: 3,
      executorAssignment: 2,
      deviceLease: lease3,
      payload: {id: 2, name: 'Bowl', unit_hint: 'unit'},
    };
    await assertSucceeds(setDoc(doc(child, newRecordPath), newRecord));
    await assertSucceeds(setDoc(doc(child, newRecordPath), {
      ...newRecord,
      payload: {id: 2, name: 'Large Bowl', unit_hint: 'unit'},
    }));
    await assertSucceeds(updateDoc(doc(child, draftPath), {id: 1, deviceLease: lease3}));

    const validDeleteBatch = writeBatch(child);
    validDeleteBatch.set(doc(child, deleteProofPath), {
      kind: 'portions',
      recordId: '2',
      consentRevision: 3,
      publisherEpoch,
      executorAssignment: 2,
      deviceLease: lease3,
      committedAt: serverTimestamp(),
    });
    validDeleteBatch.delete(doc(child, newRecordPath));
    await assertSucceeds(validDeleteBatch.commit());

    // A confirmed restore freezes otherwise authorized publication while it
    // reads its snapshot; the grant's existing sharing consent is preserved.
    const lease4 = '4'.repeat(32);
    await assertSucceeds(updateDoc(doc(child, controlPath), {
      deviceLease: lease4, leaseCounter: 3, executorAssignment: 3,
      retiredDeviceLeases: [lease2, lease3], phase: 'transferring',
    }));
    const frozenRecord = {...newRecord, deviceLease: lease4, executorAssignment: 3};
    await assertFails(setDoc(doc(child, newRecordPath), frozenRecord));
    await assertSucceeds(listChildPortions(child));
    // A replacement phone can recover a confirmed but abandoned transfer.
    const lease5 = '5'.repeat(32);
    await assertSucceeds(runTransaction(child, async transaction => {
      await transaction.get(doc(child, controlPath));
      transaction.update(doc(child, controlPath), {
        deviceLease: lease5, leaseCounter: 4, executorAssignment: 4,
        retiredDeviceLeases: [lease2, lease3, lease4], phase: 'transferring',
      });
    }));
    await assertSucceeds(updateDoc(doc(child, controlPath), {phase: 'active', leaseCounter: 5}));
    await assertSucceeds(setDoc(doc(child, newRecordPath), {...frozenRecord, deviceLease: lease5, executorAssignment: 4}));
    // A bounded group of normal upserts shares the same grant transaction.
    await assertSucceeds(runTransaction(child, async transaction => {
      await transaction.get(doc(child, 'users/child/family/current'));
      await transaction.get(doc(child, controlPath));
      for (let i = 100; i < 125; i++) {
        transaction.set(doc(child, `${entries}/portions/${i}`), {
          ...portionRecord, id: String(i), consentRevision: 3,
          deviceLease: lease5, executorAssignment: 4,
          payload: {id: i, name: `Synthetic ${i}`, unit_hint: 'unit'},
        });
      }
    }));
    assert.equal((await store.doc(`${entries}/portions/124`).get()).data().id, '124');
    const count = await assertSucceeds(getCountFromServer(query(
      collection(child, `${entries}/portions`), where('kind', '==', 'portions'),
      where('sourceId', '==', sourceId), where('deleted', '==', false), limit(200),
    )));
    assert.ok(count.data().count >= 25);
  } finally {
    await deleteApp(admin);
    await environment.cleanup();
  }
});

test('legacy lease adoption preserves disabled consent and supports a later revision', async () => {
  const environment = await initializeTestEnvironment({
    projectId: `demo-disabled-adoption-${process.pid}`,
    firestore: {rules: readFileSync(resolve(__dirname, '../../firestore.rules'), 'utf8')},
  });
  const sourceId = 'a'.repeat(32);
  const family = 'families/synthetic';
  const grant = `${family}/typedMirrorControls/${sourceId}`;
  const epoch = 'b'.repeat(32);
  const lease = 'c'.repeat(32);
  try {
    await environment.withSecurityRulesDisabled(async context => {
      const db = context.firestore();
      const seed = writeBatch(db);
      seed.set(doc(db, family), {childUid: 'child', managerUids: ['parent'], memberUids: ['child', 'parent']});
      seed.set(doc(db, `${family}/members/child`), {role: 'child'});
      seed.set(doc(db, 'users/child/family/current'), {familyId: 'synthetic', role: 'child'});
      seed.set(doc(db, `${family}/mirror/source`), {sourceId, ownerUid: 'child', sequence: 0});
      seed.set(doc(db, grant), {sourceId, enabled: false, consentRevision: 2, publisherEpoch: epoch});
      await seed.commit();
    });
    const db = environment.authenticatedContext('child', {firebase: {sign_in_provider: 'google.com'}, email_verified: true}).firestore();
    await assertSucceeds(runTransaction(db, async transaction => {
      await transaction.get(doc(db, grant));
      transaction.update(doc(db, grant), {deviceLease: lease, leaseCounter: 1, executorAssignment: 1, enabled: false, consentRevision: 2});
    }));
    assert.equal((await assertSucceeds(getDoc(doc(db, grant)))).data().enabled, false);
    await assertSucceeds(updateDoc(doc(db, grant), {enabled: true, consentRevision: 5, leaseCounter: 2}));
    assert.equal((await assertSucceeds(getDoc(doc(db, grant)))).data().deviceLease, lease);
  } finally {
    await environment.cleanup();
  }
});
