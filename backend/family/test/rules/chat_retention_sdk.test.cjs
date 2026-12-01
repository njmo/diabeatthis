'use strict';

const {test} = require('node:test');
const assert = require('node:assert/strict');
const {initializeApp, deleteApp} = require('firebase-admin/app');
const {getFirestore} = require('firebase-admin/firestore');
const {createChatRetention} = require('../../common/chat_retention.cjs');
const {createFamilyNotificationDispatcher} = require('../../common/family_notification_events.cjs');
const {hash} = require('../../common/security.cjs');

test('a policy change deletes only overdue family messages and refreshes TTL on surviving copies', async () => {
  const app = initializeApp({projectId: `demo-chat-retention-policy-${process.pid}`}, 'retention-sdk');
  const store = getFirestore(app);
  const day = 86400000;
  const now = Date.UTC(2026, 10, 26, 20);
  const service = createChatRetention({store, now: () => now});
  const family = store.collection('families').doc('retention-family');
  const policy = family.collection('chatConfig').doc('current');
  const messages = family.collection('chat/family/messages');
  const privateMessage = family.collection('chat/parent/messages').doc('private');
  const inbox = family.collection('chatInboxes').doc(hash('parent:epoch'));
  const other = store.doc('families/other/chat/family/messages/old');
  const retentionRef = id => family.collection('chatRetentionRefs').doc(id);
  const rows = id => [
    messages.doc(id),
    inbox.collection('chatMessageIndex').doc(id),
    inbox.collection('messageBodies').doc(id),
  ];
  try {
    const input = (age) => ({
      conversationId: 'family', createdAt: new Date(now - age), participants: {parent: 'epoch'},
      retentionDeleteAfter: new Date(now + 7 * day),
    });
    await policy.set({retention: 'day', revision: 2, cycleStartedAt: new Date(now)});
    const seedGroup = (id, age) => Promise.all([
      ...rows(id).map(ref => ref.set(input(age))),
      retentionRef(id).set({createdAt: new Date(now - age)}),
    ]);
    await Promise.all([
      seedGroup('old', day * 2),
      seedGroup('recent', day / 2),
      privateMessage.set({...input(day * 2), conversationId: 'parent'}),
      other.set(input(day * 2)),
    ]);
    await service.onPolicyChanged(family.id, 1);
    assert.equal((await rows('old')[0].get()).exists, true);
    await service.onPolicyChanged(family.id, 2);
    for (const ref of rows('old')) assert.equal((await ref.get()).exists, false);
    assert.equal((await retentionRef('old').get()).exists, false);
    assert.equal((await privateMessage.get()).exists, false);
    for (const ref of rows('recent')) {
      assert.equal((await ref.get()).data().retentionDeleteAfter.toMillis(), now + day / 2);
    }
    assert.equal((await retentionRef('recent').get()).data().retentionDeleteAfter.toMillis(), now + day / 2);
    assert.equal((await other.get()).exists, true);
    await policy.set({retention: 'unlimited', revision: 3, cycleStartedAt: new Date(now)});
    await service.onPolicyChanged(family.id, 3);
    for (const ref of rows('recent')) assert.equal((await ref.get()).data().retentionDeleteAfter, null);
    assert.equal((await retentionRef('recent').get()).data().retentionDeleteAfter, null);

    // A newer policy may arrive before the shorter policy's trigger runs.
    await seedGroup('delayed', day * 2);
    await policy.set({retention: 'day', revision: 4, cycleStartedAt: new Date(now)});
    await policy.set({
      retention: 'unlimited', revision: 5, cycleStartedAt: new Date(now),
      retiredBefore: now - day,
    });
    await service.onPolicyChanged(family.id, 4);
    assert.equal((await rows('delayed')[0].get()).exists, true);
    await service.onPolicyChanged(family.id, 5);
    for (const ref of rows('delayed')) assert.equal((await ref.get()).exists, false);
    assert.equal((await retentionRef('delayed').get()).exists, false);
    assert.equal((await rows('recent')[0].get()).exists, true);
  } finally {
    await store.terminate();
    await deleteApp(app);
  }
});

test('chat dispatch skips expired messages without changing retention data', async () => {
  const app = initializeApp({projectId: `demo-chat-retention-dispatch-${process.pid}`}, 'retention-dispatch');
  const store = getFirestore(app);
  const day = 86_400_000;
  const now = Date.UTC(2026, 10, 26, 20);
  const family = store.doc('families/retention-dispatch');
  const messages = family.collection('chat/family/messages');
  const delivered = [];
  const dispatch = createFamilyNotificationDispatcher({
    store,
    now: () => now,
    chatNotifications: {
      async dispatchMessage(familyId, id, message) {
        assert.equal(familyId, family.id);
        assert.equal(message.retentionDeleteAfter, undefined);
        delivered.push(id);
      },
    },
  });
  try {
    await family.collection('chatConfig').doc('current').set({retention: 'day', revision: 1});
    for (const [id, age] of [['recent', day / 2], ['expired', day * 2]]) {
      const event = {type: 'chat', familyId: family.id, conversationId: 'family', messageId: id, senderUid: 'child'};
      await messages.doc(id).set({conversationId: 'family', senderUid: 'child', createdAt: new Date(now - age)});
      await dispatch(`chat:${family.id}:${id}`, event);
    }
    assert.deepEqual(delivered, ['recent']);
    assert.equal((await messages.doc('expired').get()).exists, true);
  } finally {
    await store.terminate();
    await deleteApp(app);
  }
});
