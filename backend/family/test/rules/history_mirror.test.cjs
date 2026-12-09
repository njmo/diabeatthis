'use strict';

const assert = require('node:assert/strict');
const {readFileSync} = require('node:fs');
const {resolve} = require('node:path');
const test = require('node:test');
const {assertFails, assertSucceeds, initializeTestEnvironment} = require('@firebase/rules-unit-testing');
const {collection, doc, getDoc, getDocs, limit, query, setDoc, updateDoc, deleteDoc, where, writeBatch, serverTimestamp} = require('firebase/firestore');

const claims = {firebase: {sign_in_provider: 'google.com'}, email_verified: true};
const sourceId = 'a'.repeat(32);
const nextSourceId = 'c'.repeat(32);
const publisherEpoch = 'b'.repeat(32);
const family = 'families/test-family';
const entries = family + '/entries/data';
const consentPath = family + '/mirror/stressConsent';

const payloads = {
  mealWizardLinks: {id: 1, dismissed: 0, meal_id: 2, remote_wizard_id: 'synthetic',
    remote_source: 'synthetic', relation_type: 'initial', created_at: 1},
  mealAdvisorResults: {meal_id: 1, result: 'synthetic', initial_wait_time: 0,
    final_wait_time: 0, wait_time_ignored: 0, extended_carbs_grams: 0,
    extended_carbs_delivery_mode: null, extended_carbs_delay_minutes: null,
    extended_carbs_duration_minutes: null, decision_reason: null, advice_source: 'synthetic',
    caregiver_uid: null, caregiver_request_id: null, version: 1, created_at: 1, updated_at: 1},
  stressEvents: {id: 1, source: 'synthetic', external_id: null, notes: 'synthetic private note',
    ended_at: null, stress_level: 'low', occurred_at: 1, recorded_at: 1},
};
function record(kind, source = sourceId) {
  return {kind, id: '1', sourceId: source, consentRevision: 1, publisherEpoch, deleted: false, payload: payloads[kind]};
}
function rows(db, kind, source = sourceId) {
  return query(collection(db, `${entries}/${kind}`), where('kind', '==', kind),
    where('sourceId', '==', source), where('consentRevision', '==', 1),
    where('deleted', '==', false), limit(100));
}

test('passive history is owner-written and stress history requires current opt-in', async () => {
  const environment = await initializeTestEnvironment({
    projectId: `demo-history-mirror-${process.pid}`,
    firestore: {rules: readFileSync(resolve(__dirname, '../../firestore.rules'), 'utf8')},
  });
  try {
    await environment.withSecurityRulesDisabled(async context => {
      const db = context.firestore();
      await Promise.all([
        setDoc(doc(db, family), {childUid: 'child', managerUids: ['parent'], memberUids: ['child', 'parent']}),
        setDoc(doc(db, family + '/members/child'), {role: 'child'}),
        setDoc(doc(db, family + '/members/parent'), {role: 'managingCaregiver'}),
        setDoc(doc(db, 'users/child/family/current'), {familyId: 'test-family', role: 'child'}),
        setDoc(doc(db, 'users/parent/family/current'), {familyId: 'test-family', role: 'managingCaregiver'}),
        setDoc(doc(db, family + '/mirror/source'), {ownerUid: 'child', sourceId, sequence: 0}),
        setDoc(doc(db, family + '/typedMirrorControls/' + sourceId),
          {sourceId, consentRevision: 1, publisherEpoch, enabled: true}),
      ]);
    });
    const child = environment.authenticatedContext('child', claims).firestore();
    const parent = environment.authenticatedContext('parent', claims).firestore();
    const outsider = environment.authenticatedContext('outsider', claims).firestore();
    const consent = {ownerUid: 'child', sourceId, enabled: true, consentRevision: 1, deviceLease: null};

    for (const kind of Object.keys(payloads)) {
      const path = `${entries}/${kind}/1`;
      const value = record(kind);
      await assertFails(setDoc(doc(parent, path), value));
      await assertFails(setDoc(doc(child, path), {...value, payload: {...value.payload, unexpected: true}}));
      await assertSucceeds(setDoc(doc(child, path), value));
      await assertSucceeds(getDoc(doc(child, path)));
      assert.equal((await assertSucceeds(getDocs(rows(child, kind)))).size, 1);
      await assertFails(getDoc(doc(outsider, path)));
      await assertFails(setDoc(doc(parent, path), value));
      await assertFails(deleteDoc(doc(parent, path)));
      if (kind !== 'stressEvents') {
        await assertSucceeds(getDoc(doc(parent, path)));
        assert.equal((await assertSucceeds(getDocs(rows(parent, kind)))).size, 1);
      } else {
        await assertFails(getDoc(doc(parent, path)));
        await assertFails(getDocs(rows(parent, kind)));
      }
    }
    const stressPath = entries + '/stressEvents/1';
    await assertFails(setDoc(doc(parent, consentPath), consent));
    await assertFails(setDoc(doc(child, consentPath), {...consent, sourceId: nextSourceId}));
    await assertFails(setDoc(doc(child, consentPath), {...consent, ownerUid: 'parent'}));
    await assertFails(setDoc(doc(child, consentPath), {...consent, enabled: 'true'}));
    await assertFails(setDoc(doc(child, consentPath), {...consent, other: 1}));
    await assertFails(setDoc(doc(child, consentPath), {...consent, consentRevision: 2}));
    await assertFails(setDoc(doc(child, consentPath), {...consent, deviceLease: '1'.repeat(32)}));
    await assertFails(getDoc(doc(parent, consentPath)));
    await assertSucceeds(setDoc(doc(child, consentPath), consent));
    await assertSucceeds(getDoc(doc(parent, consentPath)));
    await assertFails(getDoc(doc(outsider, consentPath)));
    await assertSucceeds(getDoc(doc(parent, stressPath)));
    assert.equal((await assertSucceeds(getDocs(rows(parent, 'stressEvents')))).size, 1);
    await assertFails(updateDoc(doc(parent, consentPath), {enabled: false}));
    await assertSucceeds(updateDoc(doc(child, consentPath), {enabled: false}));
    await assertSucceeds(getDoc(doc(parent, consentPath)));
    await assertFails(getDoc(doc(parent, stressPath)));
    await assertFails(getDocs(rows(parent, 'stressEvents')));
    await assertSucceeds(getDoc(doc(child, stressPath)));
    await assertSucceeds(updateDoc(doc(child, consentPath), {enabled: true}));

    // Simulate an authorized source rotation. The previous consent cannot grant
    // access to any record in the replacement generation.
    await environment.withSecurityRulesDisabled(async context => {
      const db = context.firestore();
      await setDoc(doc(db, family + '/mirror/source'), {ownerUid: 'child', sourceId: nextSourceId, sequence: 0});
      await setDoc(doc(db, family + '/typedMirrorControls/' + nextSourceId),
        {sourceId: nextSourceId, consentRevision: 1, publisherEpoch, enabled: true, previousSourceId: sourceId});
      await setDoc(doc(db, stressPath), record('stressEvents', nextSourceId));
    });
    await assertFails(getDoc(doc(parent, consentPath)));
    await assertFails(getDoc(doc(parent, stressPath)));
    await assertFails(getDocs(rows(parent, 'stressEvents', nextSourceId)));
    await assertSucceeds(setDoc(doc(child, consentPath), {...consent, sourceId: nextSourceId}));
    await assertSucceeds(getDoc(doc(parent, stressPath)));
    // Switching the writer lease alone preserves consent; writing consent
    // requires the current lease. Advancing general consent revokes old stress scope.
    const lease = '1'.repeat(32);
    await environment.withSecurityRulesDisabled(async context => {
      const db = context.firestore();
      await updateDoc(doc(db, family + '/typedMirrorControls/' + nextSourceId),
        {deviceLease: lease, leaseCounter: 1});
    });
    await assertSucceeds(getDoc(doc(parent, stressPath)));
    await assertFails(setDoc(doc(child, consentPath), {...consent, sourceId: nextSourceId}));
    await assertSucceeds(setDoc(doc(child, consentPath), {...consent, sourceId: nextSourceId, deviceLease: lease}));
    await environment.withSecurityRulesDisabled(async context => {
      const db = context.firestore();
      await updateDoc(doc(db, family + '/typedMirrorControls/' + nextSourceId), {consentRevision: 2});
      await updateDoc(doc(db, stressPath), {consentRevision: 2});
    });
    await assertFails(getDoc(doc(parent, stressPath)));
    await assertFails(getDoc(doc(parent, consentPath)));
    await assertSucceeds(setDoc(doc(child, consentPath),
      {...consent, sourceId: nextSourceId, deviceLease: lease, consentRevision: 2}));
    await assertSucceeds(getDoc(doc(parent, stressPath)));
  } finally {
    await environment.cleanup();
  }
});

test('solo generations remain scoped to the verified owner and can be removed after joining a family', async () => {
  const environment = await initializeTestEnvironment({
    projectId: `demo-solo-history-${process.pid}`,
    firestore: {rules: readFileSync(resolve(__dirname, '../../firestore.rules'), 'utf8')},
  });
  try {
    const owner = environment.authenticatedContext('solo', claims).firestore();
    const other = environment.authenticatedContext('other', claims).firestore();
    const anonymous = environment.unauthenticatedContext().firestore();
    const unverified = environment.authenticatedContext('solo', {...claims, email_verified: false}).firestore();
    const head = 'soloMirrors/solo';
    const generationId = 'e'.repeat(32);
    const marker = `${head}/generations/${generationId}`;
    const generation = marker + '/records';
    const path = generation + '/stressEvents_1';
    const value = {kind: 'stressEvents', id: '1', payload: payloads.stressEvents};
    const metadata = {formatVersion: 1, generationId, recordCount: 1, digest: 'f'.repeat(64)};
    await assertFails(setDoc(doc(other, path), value));
    await assertFails(setDoc(doc(owner, path), value));
    await assertFails(setDoc(doc(other, marker), {state: 'staging', createdAt: serverTimestamp()}));
    await assertFails(setDoc(doc(owner, marker), {state: 'published', createdAt: serverTimestamp()}));
    await assertSucceeds(setDoc(doc(owner, marker), {state: 'staging', createdAt: serverTimestamp()}));
    await assertFails(updateDoc(doc(owner, marker), {state: 'published'}));
    await assertFails(updateDoc(doc(owner, marker), {state: 'deleting'}));
    await assertFails(setDoc(doc(unverified, path), value));
    await assertFails(setDoc(doc(owner, generation + '/stressEvents_2'), value));
    await assertFails(setDoc(doc(owner, generation + '/workflowLocks_1'), {
      kind: 'workflowLocks', id: '1',
      payload: {id: 1, kind: 'synthetic', entity_id: 1, phase: 'synthetic', active: 1, updated_at: 1},
    }));
    await assertSucceeds(setDoc(doc(owner, path), value));
    await assertFails(setDoc(doc(owner, path), value));
    await assertFails(deleteDoc(doc(owner, path)));
    await assertFails(setDoc(doc(other, head), metadata));
    await assertFails(setDoc(doc(owner, head), {...metadata, unexpected: true}));
    await assertFails(setDoc(doc(owner, head), metadata));
    const publish = writeBatch(owner);
    publish.update(doc(owner, marker), {state: 'published'});
    publish.set(doc(owner, head), metadata);
    await assertSucceeds(publish.commit());
    await assertFails(deleteDoc(doc(owner, head)));
    await assertFails(updateDoc(doc(owner, marker), {state: 'deleting'}));
    await assertFails(deleteDoc(doc(owner, marker)));
    await assertFails(deleteDoc(doc(owner, path)));
    await assertFails(getDoc(doc(other, marker)));
    assert.equal((await assertSucceeds(getDocs(query(collection(owner, head + '/generations'), limit(200))))).size, 1);
    await assertSucceeds(getDoc(doc(owner, head)));
    await assertSucceeds(getDoc(doc(owner, path)));
    assert.equal((await assertSucceeds(getDocs(query(collection(owner, generation), limit(200))))).size, 1);
    await assertFails(getDocs(collection(owner, generation)));
    await assertFails(getDoc(doc(other, head)));
    await assertFails(getDoc(doc(other, path)));
    await assertFails(getDocs(query(collection(other, generation), limit(200))));
    await assertFails(getDoc(doc(anonymous, path)));
    await assertFails(getDoc(doc(unverified, path)));
    await assertFails(setDoc(doc(owner, generation + '/stressEvents_2'), {
      ...value, id: '2', payload: {...value.payload, id: 2},
    }));
    await environment.withSecurityRulesDisabled(context => setDoc(
      doc(context.firestore(), 'users/solo/family/current'), {familyId: 'test-family', role: 'child'}));
    await assertSucceeds(getDoc(doc(owner, head)));
    await assertSucceeds(getDocs(query(collection(owner, generation), limit(200))));
    const clearing = writeBatch(owner);
    clearing.update(doc(owner, marker), {state: 'deleting'});
    clearing.delete(doc(owner, head));
    await assertSucceeds(clearing.commit());
    await assertFails(setDoc(doc(owner, head), metadata));
    await assertSucceeds(deleteDoc(doc(owner, path)));
    await assertSucceeds(deleteDoc(doc(owner, marker)));

    assert.equal((await assertSucceeds(getDoc(doc(owner, head)))).exists(), false);
    assert.equal((await assertSucceeds(getDoc(doc(owner, path)))).exists(), false);
    assert.equal((await assertSucceeds(getDocs(query(collection(owner, generation), limit(200))))).size, 0);
    await assertFails(setDoc(doc(owner, head), metadata));
  } finally {
    await environment.cleanup();
  }
});
