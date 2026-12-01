'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const {readFileSync} = require('node:fs');
const {resolve} = require('node:path');
const {initializeApp, deleteApp} = require('firebase-admin/app');
const {getFirestore} = require('firebase-admin/firestore');
const {initializeTestEnvironment, assertFails, assertSucceeds} = require('@firebase/rules-unit-testing');
const {doc, getDoc, updateDoc} = require('firebase/firestore');
const {createFamilyService} = require('../../common/family_service.cjs');
const {migrateFamilyMembership} = require('../../tools/migrate_family_membership.cjs');

process.env.PAIRING_HMAC_KEY = 'local-family-status-test-secret';

test('SDK reads pairing status and current roster without access to invitation secrets', async () => {
  const projectId = 'demo-diabeatthis-family-status-sdk';
  const app = initializeApp({projectId}, 'family-status-sdk');
  const store = getFirestore(app);
  const env = await initializeTestEnvironment({
    projectId,
    firestore: {rules: readFileSync(resolve(__dirname, '../../firestore.rules'), 'utf8')},
  });
  const service = createFamilyService({store, auth: {getUser: async uid => ({
    emailVerified: true, email: `${uid}@example.test`,
    providerData: [{providerId: 'google.com', displayName: uid, email: `${uid}@example.test`}],
  })}});
  const verified = {email_verified: true, firebase: {sign_in_provider: 'google.com'}};
  const client = uid => env.authenticatedContext(uid, verified).firestore();
  const read = (db, path) => getDoc(doc(db, path));
  try {
    const child = client('child');
    const parent = client('parent');
    const stranger = client('stranger');
    const invitation = await service.createInvite('child', {});
    const id = invitation.id;
    const binding = (await assertSucceeds(read(child, 'users/child/family/current'))).data();
    const legacy = store.doc('familyAccounts/child');
    const current = store.doc('users/child/family/current');
    const profile = store.doc(`families/${binding.familyId}/chatProfiles/child`);
    assert.deepEqual((await legacy.get()).data(), binding);
    await current.delete();
    await profile.delete();
    await assertFails(read(child, 'familyAccounts/child'));
    assert.equal((await migrateFamilyMembership(store)).pending, 1);
    assert.equal((await current.get()).exists, false);
    const migrated = await migrateFamilyMembership(store, {apply: true});
    assert.equal(migrated.copied, 1);
    assert.equal(migrated.profilesCreated, 1);
    assert.deepEqual((await assertSucceeds(read(child, current.path))).data(), binding);
    assert.deepEqual((await legacy.get()).data(), binding);
    assert.equal((await migrateFamilyMembership(store, {apply: true})).current, 1);
    const familyPath = `families/${binding.familyId}`;
    const statusPath = `familyInvitationStatus/${id}`;
    assert.equal((await assertSucceeds(read(child, statusPath))).data().state, 'open');
    await assertFails(read(stranger, statusPath));
    await assertFails(read(parent, `pairingInvites/${id}`));
    await service.requestJoin('parent', {inviteId: id, token: invitation.token});
    const ownRequest = (await assertSucceeds(read(parent, 'familyJoinRequests/parent'))).data();
    assert.equal(ownRequest.inviteId, id);
    assert.equal(ownRequest.state, 'pending');
    assert.equal(ownRequest.familyId, undefined);
    await assertFails(read(parent, statusPath));
    await assertFails(read(parent, familyPath));
    await assertFails(read(parent, `${familyPath}/joinApprovals/${id}`));
    assert.equal((await assertSucceeds(read(child, `${familyPath}/joinApprovals/${id}`))).data().email, 'parent@example.test');
    await assertFails(updateDoc(doc(parent, statusPath), {state: 'accepted'}));
    await service.decide('child', {inviteId: id, approve: true});
    assert.equal((await assertSucceeds(read(parent, statusPath))).data().state, 'accepted');
    assert.deepEqual((await assertSucceeds(read(parent, familyPath))).data().managerUids, ['parent']);
    await assertSucceeds(read(child, `${familyPath}/chatProfiles/parent`));
    await assertFails(read(child, `${familyPath}/members/parent`));
    const second = await service.createInvite('child', {});
    await service.requestJoin('stranger', {code: second.shortCode});
    await assertFails(read(child, `${familyPath}/joinApprovals/${second.id}`));
    await assertSucceeds(read(parent, `${familyPath}/joinApprovals/${second.id}`));
    await service.disconnect('parent', {memberId: 'self'});
    assert.equal((await store.doc('users/parent/family/current').get()).exists, false);
    assert.equal((await store.doc('familyAccounts/parent').get()).exists, false);
    await assertFails(read(parent, familyPath));
    assert.equal((await assertSucceeds(read(stranger, 'familyJoinRequests/stranger'))).data().state, 'cancelled');
  } finally {
    await env.cleanup();
    await store.terminate();
    await deleteApp(app);
  }
});
