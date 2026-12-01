'use strict';
process.env.PAIRING_HMAC_KEY = 'pairing-code-test-secret';
const test = require('node:test'); const assert = require('node:assert/strict');
const {createFamilyService} = require('../common/family_service.cjs');
const {hash} = require('../common/security.cjs');
const {MemoryStore} = require('./memory_store.cjs');
function fixture() {
  const store = new MemoryStore(); let time = 1000000;
  const auth = {getUser: async uid => ({emailVerified: true, providerData: [{providerId: 'google.com', displayName: uid, email: `${uid}@example.test`, photoURL: 'https://example.test/avatar'}]})};
  return {store, service: createFamilyService({store, auth, now: () => time}), advance: ms => {time += ms;}};
}
async function pair(service, child, parent) {
  const invite = await service.createInvite(child, {});
  await service.requestJoin(parent, {inviteId: invite.id, token: invite.token});
  await service.decide(child, {inviteId: invite.id, approve: true}); return invite;
}
test('scanning only creates a pending request; first membership needs child approval', async () => {
  const {service, store} = fixture(); const invite = await service.createInvite('child', {});
  assert.notEqual(store.values.get(`pairingInvites/${invite.id}`).tokenHash, invite.token);
  await service.requestJoin('parent', {inviteId: invite.id, token: invite.token});
  assert.equal([...store.values.keys()].some(path => path.startsWith('familyNotificationEvents/join:')), false);
  assert.deepEqual((await service.status('parent', {})).members, []);
  assert.equal((await service.status('child', {})).pending.displayName, 'parent');
  await assert.rejects(service.decide('stranger', {inviteId: invite.id, approve: true}));
  await service.decide('child', {inviteId: invite.id, approve: true});
  assert.equal((await service.status('parent', {})).members[0].id, 'child');
  await assert.rejects(service.requestJoin('other', {inviteId: invite.id, token: invite.token}));
});
test('first child approval initializes a typed grant on a fresh mirror', async () => {
  const {service, store} = fixture();
  const invite = await service.createInvite('child', {});
  await service.requestJoin('parent', {inviteId: invite.id, token: invite.token});
  const mirrorConsent = {
    sourceId: 'a'.repeat(32), consentRevision: 1, publisherEpoch: 'b'.repeat(32),
  };
  const approval = {inviteId: invite.id, approve: true, mirrorConsent};
  const family = store.values.get('users/child/family/current').familyId;
  const control = `families/${family}/typedMirrorControls/${mirrorConsent.sourceId}`;
  await assert.rejects(service.decide('parent', approval));
  assert.equal(store.values.has(control), false);
  await service.decide('child', approval);
  assert.deepEqual(store.values.get(control), {...mirrorConsent, enabled: true});
  assert.deepEqual(store.values.get(`families/${family}/mirror/source`), {
    ownerUid: 'child', sourceId: mirrorConsent.sourceId, sequence: 0,
  });

  const extra = await service.createInvite('child', {});
  await service.requestJoin('second', {inviteId: extra.id, token: extra.token});
  await assert.rejects(service.decide('parent', {
    inviteId: extra.id, approve: true,
    mirrorConsent: {...mirrorConsent, consentRevision: 2},
  }));
  assert.deepEqual(store.values.get(control), {...mirrorConsent, enabled: true});
});
test('pairing without publication consent preserves an existing family source', async () => {
  const {service, store} = fixture();
  await service.createInvite('child', {});
  const family = store.values.get('users/child/family/current').familyId;
  const source = {ownerUid: 'child', sourceId: 'source', sequence: 0};
  store.values.set(`families/${family}/mirror/source`, source);
  await pair(service, 'child', 'parent');
  assert.deepEqual(store.values.get(`families/${family}/mirror/source`), source);
});
test('expired, forged, self and superseded invites cannot grant access', async () => {
  const {service, advance} = fixture(); const old = await service.createInvite('child', {}); const next = await service.createInvite('child', {});
  await assert.rejects(service.requestJoin('stranger', {inviteId: old.id, token: old.token}));
  await assert.rejects(service.requestJoin('stranger', {inviteId: next.id, token: 'x'.repeat(43)}));
  await assert.rejects(service.requestJoin('child', {inviteId: next.id, token: next.token}));
  advance(300001); await assert.rejects(service.requestJoin('stranger', {inviteId: next.id, token: next.token}));
});
test('concurrent claims reserve one identity; neither gets membership automatically', async () => {
  const {service} = fixture(); const invite = await service.createInvite('child', {});
  const results = await Promise.allSettled(['parent', 'attacker'].map(uid => service.requestJoin(uid, {inviteId: invite.id, token: invite.token})));
  assert.equal(results.filter(r => r.status === 'fulfilled').length, 1);
  assert.deepEqual((await service.status('parent', {})).members, []); assert.deepEqual((await service.status('attacker', {})).members, []);
});
test('existing manager must approve additional accounts, including after child reinstall', async () => {
  const {service} = fixture(); await pair(service, 'child', 'parent');
  const invite = await service.createInvite('child', {}); await service.requestJoin('parent2', {inviteId: invite.id, token: invite.token});
  await assert.rejects(service.decide('child', {inviteId: invite.id, approve: true}));
  assert.equal((await service.status('child', {})).pending, null);
  await service.decide('parent', {inviteId: invite.id, approve: true});
  assert.equal((await service.status('parent2', {})).members.length, 2);
});
test('cross-family status selectors, membership writes, approvals and removals fail', async () => {
  const {service} = fixture(); await pair(service, 'childA', 'parentA'); await pair(service, 'childB', 'parentB');
  await assert.rejects(service.status('parentA', {familyId: 'other'}));
  await assert.rejects(service.disconnect('parentA', {memberId: 'parentB'}));
  const invite = await service.createInvite('childB', {}); await service.requestJoin('candidate', {inviteId: invite.id, token: invite.token});
  await assert.rejects(service.decide('parentA', {inviteId: invite.id, approve: true}));
  await assert.rejects(service.requestJoin('candidate', {inviteId: invite.id, token: invite.token, role: 'child'}));
});
test('child cannot remove caregivers or reopen setup, while caregiver can leave their own family', async () => {
  const {service, advance} = fixture(); await pair(service, 'child', 'parent'); await service.finalize('child', {});
  await assert.rejects(service.disconnect('child', {memberId: 'parent'}));
  await assert.rejects(service.createInvite('parent', {}));
  await service.disconnect('parent', {memberId: 'self'});
  assert.deepEqual((await service.status('parent', {})).members, []);
  assert.deepEqual((await service.status('child', {})).members, []);
  const second = fixture(); await pair(second.service, 'child', 'parent'); second.advance(900001);
  await assert.rejects(second.service.disconnect('child', {memberId: 'parent'}));
  advance(1);
});
test('revocation removes account access immediately; another manager remains', async () => {
  const {service, store} = fixture(); await pair(service, 'child', 'parent'); await service.finalize('child', {});
  const invite = await service.createInvite('child', {});
  const join = {inviteId: invite.id, token: invite.token};
  assert.deepEqual(await service.requestJoin('parent2', join), {pending: true});
  assert.deepEqual(await service.requestJoin('parent2', {code: invite.shortCode}), {pending: true});
  const {familyId} = store.values.get('users/parent/family/current');
  const event = `familyNotificationEvents/join:${familyId}:${invite.id}`;
  assert.deepEqual(store.values.get(event), {type: 'familyJoin', familyId, inviteId: invite.id});
  assert.equal([...store.values.keys()].filter(path => path.startsWith('familyNotificationEvents/join:')).length, 1);
  await service.decide('parent', {inviteId: invite.id, approve: true});
  const member = store.values.get(`families/${familyId}/members/parent2`);
  const epoch = hash(JSON.stringify([member.invitationId ?? '', member.joinedAt ?? 0]));
  const slots = 'familyPushDevices/parent2/slots';
  store.values.set(`${slots}/0`, {familyId, epoch});
  store.values.set(`${slots}/1`, {familyId, epoch: 'different-epoch'});
  store.values.set(`${slots}/2`, {familyId: 'different-family', epoch});
  const owner = hash(`parent2:${epoch}`);
  const familyPath = `families/${familyId}`;
  const scopedChat = ['chatShortcutOrders', 'chatShortcuts', 'chatInboxes'].map(kind => `${familyPath}/${kind}/${owner}`);
  for (const path of scopedChat) store.values.set(path, {});
  const sharedShortcuts = `${familyPath}/chatShortcuts/questions`;
  store.values.set(sharedShortcuts, {});
  await service.disconnect('parent', {memberId: 'parent2'});
  for (const path of scopedChat) assert.equal(store.values.has(path), false);
  assert.equal(store.values.has(sharedShortcuts), true);
  assert.equal(store.values.has(`${slots}/0`), false);
  assert.equal(store.values.has(`${slots}/1`), true);
  assert.equal(store.values.has(`${slots}/2`), true);
  assert.deepEqual((await service.status('parent2', {})).members, []);
  await assert.rejects(service.decide('parent2', {inviteId: invite.id, approve: true}));
});
test('rate limiting counts concurrent invalid attempts', async () => {
  const {service} = fixture(); const outcomes = await Promise.allSettled(Array.from({length: 12}, () => service.requestJoin('attacker', {inviteId: 'x'.repeat(43), token: 'y'.repeat(43)})));
  assert.equal(outcomes.filter(r => r.reason?.code === 'resource-exhausted').length, 2);
});
test('two visible devices plus action refreshes fit the status budget', async () => {
  const {service} = fixture();
  const requests = Array.from({length: 50}, () => service.status('parent', {}));
  assert.equal((await Promise.all(requests)).length, 50);
});
test('forged initial-setup flags never grant child removal authority', async () => {
  const {service} = fixture();
  await assert.rejects(service.createInvite('child', {initialSetup: true}));
  await pair(service, 'child', 'parent');
  await assert.rejects(service.createInvite('child', {initialSetup: true}));
  await assert.rejects(service.disconnect('child', {memberId: 'parent'}));
  await service.finalize('child', {});
  await assert.rejects(service.disconnect('child', {memberId: 'parent'}));
});
test('candidate sees only their own rejection or expiry, never family details', async () => {
  const {service, advance} = fixture();
  const invite = await service.createInvite('child', {});
  await service.requestJoin('candidate', {inviteId: invite.id, token: invite.token});
  assert.equal((await service.status('candidate', {})).joinState, 'pending');
  assert.equal((await service.status('stranger', {})).joinState, null);
  await service.decide('child', {inviteId: invite.id, approve: false});
  assert.deepEqual(await service.status('candidate', {}), {members: [], pending: null, joinState: 'rejected'});
  assert.equal((await service.status('child', {})).invitationState, 'rejected');
  const next = await service.createInvite('child', {});
  await service.requestJoin('candidate', {inviteId: next.id, token: next.token});
  advance(300001);
  assert.equal((await service.status('candidate', {})).joinState, 'expired');
});
test('a new claim cancels the candidate previous pending request atomically', async () => {
  const {service} = fixture(); const first = await service.createInvite('childA', {}); const next = await service.createInvite('childB', {});
  await service.requestJoin('candidate', {inviteId: first.id, token: first.token});
  await service.requestJoin('candidate', {inviteId: next.id, token: next.token});
  await assert.rejects(service.decide('childA', {inviteId: first.id, approve: true}));
  await service.decide('childB', {inviteId: next.id, approve: true});
  assert.equal((await service.status('candidate', {})).members[0].id, 'childB');
});
test('replacement invites have monotonic versions and cancel a pending scan', async () => {
  const {service} = fixture(); const first = await service.createInvite('child', {});
  await service.requestJoin('parent', {inviteId: first.id, token: first.token});
  const next = await service.createInvite('child', {});
  assert.ok(next.revision > first.revision);
  const status = await service.status('child', {});
  assert.equal(status.activeInvitationId, next.id); assert.equal(status.activeInvitationRevision, next.revision);
  assert.equal((await service.status('parent', {})).joinState, 'cancelled');
});

test('family status omits invite credentials and clears revoked membership', async () => {
  const {service} = fixture();
  const invite = await service.createInvite('child', {});
  await service.requestJoin('parent', {inviteId: invite.id, token: invite.token});
  const child = await service.status('child', {});
  const parent = await service.status('parent', {});
  assert.equal(child.pending.id, invite.id);
  assert.equal(parent.joinState, 'pending');
  assert.equal(parent.familyId, undefined);
  assert.ok(!JSON.stringify([child, parent]).includes(invite.token));
  await service.decide('child', {inviteId: invite.id, approve: true});
  assert.equal((await service.status('parent', {})).members[0].id, 'child');
  await service.disconnect('parent', {memberId: 'self'});
  const revoked = await service.status('parent', {});
  assert.equal(revoked.joinState, 'revoked');
  assert.deepEqual(revoked.members, []);
});
