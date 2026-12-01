'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const {createFamilyNotificationDispatcher, notificationEventExpired, retainFailedNotificationEvent} = require('../common/family_notification_events.cjs');
const {MemoryStore} = require('./memory_store.cjs');
const {hash} = require('../common/security.cjs');

test('family join signals only current managers with eligible device slots before expiry', async () => {
  const store = new MemoryStore();
  const document = store.doc.bind(store);
  store.doc = path => ({...document(path), delete: async () => store.values.delete(path)});
  const eventId = 'join:family:invite';
  const event = {type: 'familyJoin', familyId: 'family', inviteId: 'invite'};
  const eventPath = `familyNotificationEvents/${eventId}`;
  store.values.set(eventPath, event);
  store.values.set('families/family', {activeInviteId: 'invite', managerUids: ['manager', 'foreign'], memberUids: ['manager', 'child']});
  store.values.set('families/family/members/manager', {role: 'managingCaregiver', joinedAt: 9});
  store.values.set('pairingInvites/invite', {familyId: 'family', state: 'pending', expiresAt: 2000});
  const slot = {familyId: 'family', epoch: hash(JSON.stringify(['', 9])), chatPush: true, token: 'current'};
  store.values.set('familyPushDevices/manager/slots/0', slot);
  store.values.set('familyPushDevices/manager/slots/1', {...slot, epoch: 'old', token: 'stale'});
  store.values.set('familyPushDevices/foreign/slots/0', {...slot, token: 'foreign'});
  const deliveries = [];
  let now = 1000;
  const dispatch = createFamilyNotificationDispatcher({store, now: () => now, messaging: {
    sendEachForMulticast: async payload => {
      deliveries.push(payload);
      return {responses: [{success: true}]};
    },
  }});
  await dispatch(eventId, event);
  await dispatch(eventId, event);
  store.values.set(eventPath, event);
  now = 2000;
  await dispatch(eventId, event);
  assert.equal(deliveries.length, 1);
  assert.deepEqual(deliveries[0].tokens, ['current']);
  assert.deepEqual(deliveries[0].data, {type: 'familyJoin', inviteId: 'invite'});
  assert.equal(store.values.has(eventPath), false);
});

test('failed notification expiry is pinned to the original document', async () => {
  const updateTime = {};
  const snapshot = {
    createTime: {toMillis: () => 1000},
    updateTime,
    ref: {update: async (data, precondition) => {
      assert.equal(data.deleteAfter.getTime(), 1000 + 86400000);
      assert.equal(precondition.lastUpdateTime, updateTime);
    }},
  };
  assert.equal(notificationEventExpired(snapshot, 1000 + 86400000 - 1), false);
  assert.equal(notificationEventExpired(snapshot, 1000 + 86400000), true);
  await retainFailedNotificationEvent(snapshot);
  for (const code of [5, 9]) {
    snapshot.ref.update = async () => { throw Object.assign(new Error('Changed'), {code}); };
    await retainFailedNotificationEvent(snapshot);
  }
});

test('one dispatcher reloads both sources and retains failed events for retry', async () => {
  const message = {senderUid: 'caregiver', conversationId: 'family'};
  const decision = {type: 'mealDecision', senderUid: 'child'};
  const rows = new Map([
    ['families/family/chat/family/messages/message', message],
    ['families/family/requests/request', decision],
  ]);
  const deleted = [], calls = [];
  const store = {doc: path => ({
    get: async () => ({exists: rows.has(path), data: () => rows.get(path)}),
    delete: async () => { deleted.push(path); },
  })};
  let fail = true;
  const dispatch = createFamilyNotificationDispatcher({
    store,
    chatNotifications: {dispatchMessage: async (...args) => calls.push(args)},
    decisionNotifications: {dispatch: async (...args) => {
      if (fail) throw new Error('FCM unavailable');
      calls.push(args);
    }},
  });
  await dispatch('chat:family:message', {
    type: 'chat', familyId: 'family', conversationId: 'family', messageId: 'message', senderUid: 'caregiver',
  });
  const eventId = 'decision-response:family:request';
  const event = {type: 'decisionResponse', familyId: 'family', requestId: 'request'};
  await assert.rejects(dispatch(eventId, event), /FCM unavailable/);
  assert.deepEqual(deleted, ['familyNotificationEvents/chat:family:message']);
  fail = false;
  await dispatch(eventId, event);
  await dispatch('invalid', event);
  assert.deepEqual(calls[0], ['family', 'message', message]);
  assert.match(calls[1][0], /^[a-f0-9]{64}$/);
  assert.deepEqual(calls[1][1], {
    familyId: 'family', childUid: 'child', recipientUid: 'child', requestId: 'request', kind: 'response',
  });
  assert.deepEqual(deleted, ['familyNotificationEvents/chat:family:message', `familyNotificationEvents/${eventId}`]);
});

test('chat notification dispatch binds the event to the message conversation', async () => {
  const message = {senderUid: 'caregiver', conversationId: 'family'};
  const deliveries = [];
  const store = {doc: () => ({get: async () => ({data: () => message}), delete: async () => {}})};
  const dispatch = createFamilyNotificationDispatcher({
    store,
    chatNotifications: {dispatchMessage: async (...args) => deliveries.push(args)},
  });
  const eventId = 'chat:family:message';
  const event = {type: 'chat', familyId: 'family', messageId: 'message', senderUid: 'caregiver'};
  await dispatch(eventId, {...event, conversationId: 'other'});
  assert.deepEqual(deliveries, []);
  await dispatch(eventId, {...event, conversationId: 'family'});
  assert.deepEqual(deliveries, [['family', 'message', message]]);
});

test('decision fan-out finishes all recipients before retrying with stable delivery IDs', async () => {
  const rows = new Map([
    ['families/family/chat/family/messages/message', {senderUid: 'child', conversationId: 'family', kind: 'familyRequest', requestId: 'request'}],
    ['families/family/requests/request', {
      type: 'mealDecision', senderUid: 'child', eligibleCaregiverKeys: ['fast:1', 'slow:2', 'slow:3'],
    }],
  ]);
  const deleted = [];
  const calls = [];
  let finishSlow;
  let startedSlow;
  const slow = new Promise(resolve => { finishSlow = resolve; });
  const started = new Promise(resolve => { startedSlow = resolve; });
  let fail = true;
  const dispatch = createFamilyNotificationDispatcher({
    store: {doc: path => ({get: async () => ({data: () => rows.get(path)}), delete: async () => deleted.push(path)})},
    chatNotifications: {dispatchMessage: async () => assert.fail('Unexpected chat dispatch')},
    decisionNotifications: {dispatch: async (id, job) => {
      calls.push([job.recipientUid, id]);
      if (!fail) return;
      if (job.recipientUid === 'fast') throw new Error('FCM unavailable');
      startedSlow();
      await slow;
    }},
  });
  const eventId = 'chat:family:message';
  const event = {type: 'chat', familyId: 'family', conversationId: 'family', messageId: 'message', senderUid: 'child'};
  let completed = false;
  const failed = assert.rejects(dispatch(eventId, event), /FCM unavailable/).then(() => { completed = true; });
  await started;
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(completed, false);
  finishSlow();
  await failed;
  assert.deepEqual(deleted, []);
  assert.deepEqual(calls.map(([uid]) => uid), ['fast', 'slow']);
  assert.notEqual(calls[0][1], calls[1][1]);
  fail = false;
  await dispatch(eventId, event);
  assert.deepEqual(calls.slice(2), calls.slice(0, 2));
  assert.deepEqual(deleted, [`familyNotificationEvents/${eventId}`]);
});
