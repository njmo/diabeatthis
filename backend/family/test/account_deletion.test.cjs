'use strict';
process.env.PAIRING_HMAC_KEY = 'pairing-code-test-secret';
const test = require('node:test'); const assert = require('node:assert/strict');
const {createFamilyService} = require('../common/family_service.cjs');
const {createAccountDeletion} = require('../common/account_deletion.cjs');
const {MemoryStore} = require('./memory_store.cjs');

function fixture() {
  const store = new MemoryStore(); const time = 1000000; const deletedUsers = [];
  const auth = {
    getUser: async uid => ({emailVerified: true, providerData: [{providerId: 'google.com', displayName: uid, email: `${uid}@example.test`, photoURL: 'https://example.test/avatar'}]}),
    deleteUser: async uid => { deletedUsers.push(uid); },
  };
  const family = createFamilyService({store, auth, now: () => time});
  const recursiveDelete = async ref => {
    for (const key of [...store.values.keys()]) {
      if (key === ref.path || key.startsWith(ref.path + '/')) store.values.delete(key);
    }
  };
  const deletion = createAccountDeletion({store, auth, family, recursiveDelete});
  return {store, family, deletion, deletedUsers};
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

  assert.deepEqual(await deletion.deleteAccount('parent', {}), {deleted: true});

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
  const {store, family, deletion, deletedUsers} = fixture();
  await pair(family, 'child', 'parent');
  await assert.rejects(deletion.deleteAccount('child', {}), {code: 'failed-precondition'});
  assert.deepEqual(deletedUsers, []);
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
  assert.equal(store.values.size, 0);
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
