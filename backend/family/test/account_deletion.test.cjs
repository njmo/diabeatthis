'use strict';
process.env.PAIRING_HMAC_KEY = 'pairing-code-test-secret';
const test = require('node:test'); const assert = require('node:assert/strict');
const {createFamilyService} = require('../common/family_service.cjs');
const {createAccountDeletion} = require('../common/account_deletion.cjs');
const {hash} = require('../common/security.cjs');
const {MemoryStore} = require('./memory_store.cjs');

function fixture(beforeRecursiveDelete) {
  const store = new MemoryStore(); const time = 1000000; const deletedUsers = [];
  const disabledUsers = [];
  const auth = {
    updateUser: async (uid, change) => { if (change.disabled) disabledUsers.push(uid); },
    revokeRefreshTokens: async () => {},
    getUser: async uid => ({emailVerified: true, providerData: [{providerId: 'google.com', displayName: uid, email: `${uid}@example.test`, photoURL: 'https://example.test/avatar'}]}),
    deleteUser: async uid => { deletedUsers.push(uid); },
  };
  const family = createFamilyService({store, auth, now: () => time});
  const recursiveDelete = async ref => {
    await beforeRecursiveDelete?.(ref, store);
    for (const key of [...store.values.keys()]) {
      if (key === ref.path || key.startsWith(ref.path + '/')) store.values.delete(key);
    }
  };
  const deletion = createAccountDeletion({store, auth, family, recursiveDelete});
  return {store, family, deletion, deletedUsers, disabledUsers};
}
async function pair(service, child, parent) {
  const invite = await service.createInvite(child, {});
  await service.requestJoin(parent, {inviteId: invite.id, token: invite.token});
  await service.decide(child, {inviteId: invite.id, approve: true});
}
const keys = store => [...store.values.keys()];

test('caregiver deletion leaves the family and erases only their own data', async () => {
  const {store, family, deletion, deletedUsers} = fixture();
  await pair(family, 'child', 'parent');
  const familyId = store.values.get('users/child/family/current').familyId;
  store.values.set('users/parent/settings/current', {language: 'pl'});
  store.values.set('soloMirrors/parent', {generationId: 'g'});
  store.values.set('soloMirrors/parent/generations/g', {state: 'published'});
  store.values.set('familyPushDevices/parent/slots/a', {familyId});
  store.values.set(`families/${familyId}/chatRetentionQueue/parent/pending/m1`, {});
  store.values.set(`families/${familyId}/entries/data/meals/1`, {name: 'Owsianka'});
  store.values.set(`families/${familyId}/requests/r1`, {senderUid: 'child', recipientUid: 'parent'});
  store.values.set(`families/${familyId}/requests/r2`, {senderUid: 'parent', recipientUid: 'child'});

  assert.deepEqual(await deletion.deleteAccount('parent', {}), {deleted: true});
  assert.ok(!keys(store).some(key => key.startsWith(`families/${familyId}/requests/`)));

  assert.deepEqual(deletedUsers, ['parent']);
  for (const key of keys(store)) {
    assert.ok(!key.includes('/parent') && !key.startsWith('soloMirrors/parent'), key);
  }
  assert.ok(!keys(store).some(key => key.startsWith('pairingInvites/')
    && store.values.get(key).candidateUid === 'parent'));
  assert.equal(store.values.get(`families/${familyId}/entries/data/meals/1`).name, 'Owsianka');
  assert.deepEqual(store.values.get(`families/${familyId}`).managerUids, []);
});

test('child deletion with linked caregivers needs an explicit guardian request', async () => {
  const {store, family, deletion, deletedUsers, disabledUsers} = fixture();
  await pair(family, 'child', 'parent');
  await assert.rejects(deletion.deleteAccount('child', {}), {code: 'failed-precondition'});
  assert.deepEqual(deletedUsers, []);
  // A refused request must not lock the child out.
  assert.deepEqual(disabledUsers, []);
  assert.equal(store.values.has(`accountDeletionFences/${hash('child')}`), false);
  assert.ok(store.values.has('users/child/family/current'));

  const familyId = store.values.get('users/child/family/current').familyId;
  store.values.set('familyPushDevices/parent/slots/a', {familyId});
  store.values.set('familyPushDevices/parent/slots/b', {familyId: 'other'});
  await deletion.deleteAccount('child', {deleteFamilyWithCaregivers: true});
  assert.deepEqual(deletedUsers, ['child']);
  assert.ok(!keys(store).some(key => key.startsWith(`families/${familyId}`)));
  assert.equal(store.values.has('users/parent/family/current'), false);
  assert.equal(store.values.has('familyPushDevices/parent/slots/a'), false);
  assert.ok(store.values.has('familyPushDevices/parent/slots/b'));
});

test('child deletion after caregivers leave removes the whole family', async () => {
  const {store, family, deletion, deletedUsers} = fixture();
  await pair(family, 'child', 'parent');
  const familyId = store.values.get('users/child/family/current').familyId;
  store.values.set(`families/${familyId}/entries/data/meals/1`, {name: 'Owsianka'});
  store.values.set('users/child/settings/synchronization', {bgSource: 'aaps'});
  await family.disconnect('parent', {memberId: 'self'});

  await deletion.deleteAccount('child', {});

  assert.deepEqual(deletedUsers, ['child']);
  assert.ok(!keys(store).some(key => key.startsWith(`families/${familyId}`)));
  assert.ok(!keys(store).some(key => key.includes('child')
    && !key.startsWith('familyRateLimits/')), keys(store).join('\n'));
  assert.ok(!keys(store).some(key => key.startsWith('pairingInvites/')
    || key.startsWith('familyInvitationStatus/') || key.startsWith('pairingCodeIndex/')));
});

test('account without a family is erased and extra arguments are rejected', async () => {
  const {store, deletion, deletedUsers} = fixture();
  store.values.set('users/solo/settings/current', {language: 'en'});
  await assert.rejects(deletion.deleteAccount('solo', {force: true}), {code: 'invalid-argument'});
  await deletion.deleteAccount('solo', {});
  assert.deepEqual(deletedUsers, ['solo']);
  assert.deepEqual(keys(store), [`accountDeletionFences/${hash('solo')}`]);
});

test('more invitations than one page are all removed', async () => {
  const {store, deletion} = fixture();
  for (let i = 0; i < 450; i++) {
    store.values.set(`pairingInvites/i${i}`, {candidateUid: 'many', candidate: {email: 'many@example.test'}});
    store.values.set(`familyInvitationStatus/i${i}`, {candidateUid: 'many'});
  }
  await deletion.deleteAccount('many', {});
  assert.ok(!keys(store).some(key => key.startsWith('pairingInvites/')
    || key.startsWith('familyInvitationStatus/')));
});

test('an interrupted child deletion can be rerun to completion', async () => {
  const {store, family, deletion, deletedUsers} = fixture();
  await pair(family, 'child', 'parent');
  await family.disconnect('parent', {memberId: 'self'});
  const familyId = store.values.get('users/child/family/current').familyId;
  // The family is gone but the child's own documents remain.
  for (const key of keys(store)) if (key.startsWith(`families/${familyId}`)) store.values.delete(key);
  store.values.set('users/child/settings/current', {language: 'pl'});

  await deletion.deleteAccount('child', {});

  assert.deepEqual(deletedUsers, ['child']);
  assert.ok(!keys(store).some(key => key.startsWith('users/child')));
});

test('family access is removed before recursive deletion and survives a retry', async () => {
  let interrupted = false;
  const {store, family, deletion} = fixture((ref, store) => {
    if (!ref.path.startsWith('families/') || !ref.path.includes('/chatRetentionQueue/')) return;
    assert.equal(store.values.has('users/parent/family/current'), false);
    if (interrupted) return;
    interrupted = true;
    throw new Error('interrupted after unlinking');
  });
  await pair(family, 'child', 'parent');
  const familyId = store.values.get('users/child/family/current').familyId;
  const pending = `families/${familyId}/chatRetentionQueue/parent/pending/message`;
  store.values.set(pending, {});
  await assert.rejects(deletion.deleteAccount('parent'), /interrupted after unlinking/);
  assert.ok(store.values.has(pending));
  await deletion.deleteAccount('parent');
  assert.equal(store.values.has(pending), false);
  assert.equal(store.values.get(`accountDeletionFences/${hash('parent')}`).membership, undefined);
});

test('the child family root disappears before its subcollections are swept', async () => {
  let checked = false;
  const {store, deletion} = fixture((ref, store) => {
    if (ref.path !== 'families/family') return;
    assert.equal(store.values.has(ref.path), false);
    checked = true;
  });
  store.values.set('families/family', {childUid: 'child', memberUids: ['child'], managerUids: []});
  store.values.set('users/child/family/current', {familyId: 'family', role: 'child'});
  const meal = 'families/family/entries/data/meals/123';
  store.values.set(meal, {});
  await deletion.deleteAccount('child');
  assert.equal(checked, true);
  assert.equal(store.values.has(meal), false);
});

test('a pending applicant\'s approval copy is removed', async () => {
  const {store, deletion} = fixture();
  store.values.set('pairingInvites/inv1', {candidateUid: 'applicant', familyId: 'fam1'});
  store.values.set('families/fam1/joinApprovals/inv1', {email: 'applicant@example.test'});
  await deletion.deleteAccount('applicant', {});
  assert.ok(!store.values.has('families/fam1/joinApprovals/inv1'));
});

test('a retried child deletion keeps a caregiver\'s newer family', async () => {
  const {store, deletion} = fixture();
  store.values.set('families/old', {childUid: 'child', memberUids: ['child', 'parent'], managerUids: ['parent']});
  store.values.set('users/child/family/current', {familyId: 'old', role: 'child'});
  // The caregiver already moved to another family before the retry.
  store.values.set('users/parent/family/current', {familyId: 'new', role: 'managingCaregiver'});
  await deletion.deleteAccount('child', {deleteFamilyWithCaregivers: true});
  assert.equal(store.values.get('users/parent/family/current').familyId, 'new');
});

test('the account is disabled before its data is swept', async () => {
  const {store, family, deletion} = fixture();
  const calls = [];
  const fence = `accountDeletionFences/${hash('solo')}`;
  const auth = {
    updateUser: async (uid, change) => {
      assert.deepEqual(store.values.get(fence), {deleteAfter: null});
      calls.push(['disable', uid, change.disabled]);
    },
    revokeRefreshTokens: async uid => { calls.push(['revoke', uid]); },
    deleteUser: async uid => { calls.push(['delete', uid]); },
  };
  const ordered = createAccountDeletion({store, auth, family, recursiveDelete: async () => {}});
  await ordered.deleteAccount('solo', {});
  assert.deepEqual(calls.map(call => call[0]), ['disable', 'revoke', 'delete']);
  assert.ok(store.values.get(fence).deleteAfter.getTime() > Date.now() + 60 * 60 * 1000);
});

test('a legacy-only caregiver leaves the family', async () => {
  const {store, deletion} = fixture();
  store.values.set('families/fam', {childUid: 'kid', memberUids: ['kid', 'old'], managerUids: ['old']});
  store.values.set('families/fam/members/old', {role: 'managingCaregiver'});
  store.values.set('familyAccounts/old', {familyId: 'fam', role: 'managingCaregiver'});
  const owner = hash('old:legacy-epoch');
  store.values.set('families/fam/chatProfiles/old', {epoch: 'legacy-epoch', displayName: 'Old'});
  store.values.set(`families/fam/chatShortcuts/${owner}`, {});
  store.values.set(`families/fam/chatShortcutOrders/${owner}`, {});
  store.values.set(`families/fam/chatInboxes/${owner}`, {});
  await deletion.deleteAccount('old', {});
  const fam = store.values.get('families/fam');
  assert.deepEqual(fam.memberUids, ['kid']);
  assert.deepEqual(fam.managerUids, []);
  assert.ok(!store.values.has('families/fam/members/old'));
  assert.ok(!store.values.has('familyAccounts/old'));
  assert.ok(!store.values.has('families/fam/chatProfiles/old'));
  for (const collection of ['chatShortcuts', 'chatShortcutOrders', 'chatInboxes']) {
    assert.ok(!store.values.has(`families/fam/${collection}/${owner}`));
  }
  assert.deepEqual(store.values.get(`families/fam/privateChatCleanup/${owner}`), {
    caregiverUid: 'old', epoch: 'legacy-epoch', conversationId: 'old',
  });
});

test('deletion removes a former caregiver from shared requests in earlier families', async () => {
  const {store, deletion} = fixture();
  for (let i = 0; i < 201; i++) {
    store.values.set(`families/a/requests/keep-${i}`, {senderUid: 'unrelated'});
  }
  const claimed = 'families/b/requests/claimed-by-deleted';
  store.values.set(claimed, {senderUid: 'child', recipientUid: 'other', claimedByUid: 'old'});
  const shared = 'families/b/requests/shared';
  store.values.set(shared, {
    senderUid: 'child', recipientUid: 'old', recipientEpoch: 'e1',
    claimedByUid: 'other', claimedByEpoch: 'e3',
    eligibleCaregiverKeys: ['old:e1', 'third:e2', 'other:e3'],
    handoverFromUid: 'old', decisionPresence: {uid: 'other'},
  });
  const presence = 'families/b/requests/presence';
  store.values.set(presence, {
    senderUid: 'child', recipientUid: 'other',
    eligibleCaregiverKeys: ['old:e1', 'other:e3'], decisionPresence: {uid: 'old'},
  });
  await deletion.deleteAccount('old');
  assert.equal(store.values.has(claimed), false);
  assert.deepEqual(store.values.get(shared), {
    senderUid: 'child', recipientUid: 'other', recipientEpoch: 'e3',
    claimedByUid: 'other', claimedByEpoch: 'e3',
    eligibleCaregiverKeys: ['third:e2', 'other:e3'], decisionPresence: {uid: 'other'},
  });
  assert.deepEqual(store.values.get(presence), {
    senderUid: 'child', recipientUid: 'other', eligibleCaregiverKeys: ['other:e3'],
  });
  assert.equal(keys(store).filter(key => key.startsWith('families/a/requests/')).length, 201);
});

test('an invite remains discoverable when cleaning its indexes fails', async () => {
  const {store, deletion} = fixture();
  store.values.set('pairingInvites/invite', {candidateUid: 'parent'});
  for (const id of ['one', 'two', 'three']) {
    store.values.set(`pairingCodeIndex/${id}`, {inviteId: 'invite'});
  }
  const runTransaction = store.runTransaction.bind(store);
  let indexReads = 0;
  store.runTransaction = action => runTransaction(tx => action({
    ...tx,
    get: ref => {
      if (ref.path === 'pairingCodeIndex' && ++indexReads === 2) {
        throw new Error('interrupted index cleanup');
      }
      return tx.get(ref);
    },
  }));
  await assert.rejects(deletion.deleteAccount('parent'), /interrupted index cleanup/);
  assert.ok(store.values.has('pairingInvites/invite'));
  assert.ok(store.values.has('pairingCodeIndex/three'));
  const fence = `accountDeletionFences/${hash('parent')}`;
  assert.deepEqual(store.values.get(fence), {deleteAfter: null});
  assert.deepEqual(await deletion.deleteAccount('parent'), {deleted: true});
  assert.deepEqual(keys(store), [fence]);
});
