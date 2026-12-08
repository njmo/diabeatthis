'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const {initializeApp, deleteApp} = require('firebase-admin/app');
const {getFirestore} = require('firebase-admin/firestore');
const {initializeTestEnvironment, assertFails, assertSucceeds: assertRulesSucceeds} = require('@firebase/rules-unit-testing');
async function assertSucceeds(operation) {
  const callsite = new Error('Expected authorized chat operation to succeed');
  try { return await assertRulesSucceeds(operation); }
  catch (error) { callsite.message += `: ${error.message}`; throw callsite; }
}
const {arrayRemove, deleteDoc, disableNetwork, enableNetwork, getDoc, setDoc, doc, collection, getDocs, limit, onSnapshot, orderBy, query, runTransaction, updateDoc, FieldPath, serverTimestamp, Timestamp, where, writeBatch} = require('firebase/firestore');
const {createChatService, DAY} = require('../support/chat_service.cjs');
const {createFamilyService} = require('../../common/family_service.cjs');
const {createChatNotifications} = require('../../common/chat_notifications.cjs');
const {createChatTreatment, WINDOW} = require('../support/chat_treatment.cjs');
const {hash} = require('../../common/security.cjs');

test('primary caregiver atomically advances family retention policy, cleanup and TTL progress', async () => {
  const projectId = `demo-chat-retention-progress-${process.pid}`;
  const app = initializeApp({projectId}, 'chat-retention-progress-rules');
  const store = getFirestore(app);
  const env = await initializeTestEnvironment({
    projectId, firestore: {rules: fs.readFileSync('firestore.rules', 'utf8')},
  });
  const fid = 'retention-progress-family';
  const child = 'retention-progress-child';
  const manager = 'retention-progress-primary';
  const secondary = 'retention-progress-secondary';
  const policyPath = `families/${fid}/chatConfig/current`;
  const progressPath = `families/${fid}/chatRetentionProgress/current`;
  const oldMessageId = 'retention-progress-expired-0001';
  const freshMessageId = 'retention-progress-fresh-00001';
  const oldMessagePath = `families/${fid}/chat/family/messages/${oldMessageId}`;
  const oldReferencePath = `families/${fid}/chatRetentionRefs/${oldMessageId}`;
  const freshMessagePath = `families/${fid}/chat/family/messages/${freshMessageId}`;
  const freshReferencePath = `families/${fid}/chatRetentionRefs/${freshMessageId}`;
  const oldAnchor = Date.now() - 3 * DAY;
  const previousBoundary = oldAnchor - 7 * DAY;
  const oldCreatedAt = new Date(oldAnchor - 8 * DAY);
  try {
    await store.doc(`families/${fid}`).set({
      childUid: child, memberUids: [child, manager, secondary], managerUids: [manager, secondary],
    });
    for (const [uid, role] of [
      [child, 'child'], [manager, 'managingCaregiver'], [secondary, 'managingCaregiver'],
    ]) {
      await store.doc(`users/${uid}/family/current`).set({familyId: fid, role});
      await store.doc(`families/${fid}/members/${uid}`).set({role, joinedAt: 1, invitationId: uid});
    }
    await store.doc(policyPath).set({
      enabled: true, retention: 'week', revision: 1, offGeneration: 0,
      shortenings: [], cycleStartedAt: new Date(oldAnchor), retiredBefore: 0,
    });
    await Promise.all([
      store.doc(oldMessagePath).set({conversationId: 'family', createdAt: oldCreatedAt}),
      store.doc(oldReferencePath).set({createdAt: oldCreatedAt}),
    ]);
    const claims = {email_verified: true, firebase: {sign_in_provider: 'google.com'}};
    const managerDb = env.authenticatedContext(manager, claims).firestore();
    const childDb = env.authenticatedContext(child, claims).firestore();

    const changePolicy = writeBatch(managerDb);
    changePolicy.update(doc(managerDb, policyPath), {
      retention: 'day', revision: 2, cycleStartedAt: serverTimestamp(),
      retiredBefore: previousBoundary,
    });
    changePolicy.set(doc(managerDb, progressPath), {
      revision: 2, phase: 'deleteFamily', cursor: null, cursorCreatedAt: null,
    });
    await assertSucceeds(changePolicy.commit());
    await assertFails(updateDoc(doc(childDb, progressPath), {
      revision: 2, phase: 'deleteFamily', cursor: null, cursorCreatedAt: null,
    }));

    const removeExpired = writeBatch(managerDb);
    removeExpired.delete(doc(managerDb, oldMessagePath));
    removeExpired.delete(doc(managerDb, oldReferencePath));
    removeExpired.update(doc(managerDb, progressPath), {
      revision: 2, phase: 'updateFamily', cursor: null, cursorCreatedAt: null,
    });
    await assertSucceeds(removeExpired.commit());
    assert.equal((await store.doc(oldMessagePath).get()).exists, false);
    assert.equal((await store.doc(oldReferencePath).get()).exists, false);

    const newAnchor = (await store.doc(policyPath).get()).data().cycleStartedAt.toMillis();
    const freshCreatedAt = new Date(newAnchor - 1);
    await Promise.all([
      store.doc(freshMessagePath).set({conversationId: 'family', createdAt: freshCreatedAt}),
      store.doc(freshReferencePath).set({createdAt: freshCreatedAt}),
    ]);
    const expectedDeadline = freshCreatedAt.getTime() + DAY;
    const finish = writeBatch(managerDb);
    finish.update(doc(managerDb, freshMessagePath), {retentionDeleteAfter: new Date(expectedDeadline)});
    finish.update(doc(managerDb, freshReferencePath), {retentionDeleteAfter: new Date(expectedDeadline)});
    finish.update(doc(managerDb, progressPath), {
      revision: 2, phase: 'done', cursor: null, cursorCreatedAt: null,
    });
    await assertSucceeds(finish.commit());
    assert.equal((await store.doc(freshMessagePath).get()).data().retentionDeleteAfter.toMillis(), expectedDeadline);
    assert.equal((await store.doc(freshReferencePath).get()).data().retentionDeleteAfter.toMillis(), expectedDeadline);
    assert.deepEqual((await store.doc(progressPath).get()).data(), {
      revision: 2, phase: 'done', cursor: null, cursorCreatedAt: null,
    });
  } finally {
    await env.cleanup();
    await store.terminate();
    await deleteApp(app);
  }
});

test('real Firestore personal clear serializes with a held send and duplicate clear preserves newer history', async () => {
  const app = initializeApp({projectId: `demo-chat-clear-${process.pid}`}, 'chat-history-clear-race');
  const store = getFirestore(app);
  const fid = 'chat-clear-family', child = 'chat-clear-child', mom = 'chat-clear-mom';
  const chat = createChatService({store, signingKey: () => 'emulator-only-secret'});
  try {
    await store.doc(`families/${fid}`).set({childUid: child, memberUids: [child, mom], managerUids: [mom]});
    for (const [uid, role] of [[child, 'child'], [mom, 'managingCaregiver']]) {
      await store.doc(`users/${uid}/family/current`).set({familyId: fid, role});
      await store.doc(`families/${fid}/members/${uid}`).set({role, joinedAt: 1, invitationId: uid});
    }
    const epoch = (await chat.getConfig(child, {})).epoch;
    const ticket = (await chat.reserve(mom, {count: 1})).tickets[0];
    let enter, release, held = false;
    const entered = new Promise(resolve => { enter = resolve; });
    const released = new Promise(resolve => { release = resolve; });
    const heldChat = createChatService({signingKey: () => 'emulator-only-secret', store: {
      doc: path => store.doc(path), collection: path => store.collection(path),
      runTransaction: action => store.runTransaction(tx => action({
        get: async ref => {
          const result = await tx.get(ref);
          if (ref.path === `familyChatAccounts/${child}` && !held) { held = true; enter(); await released; }
          return result;
        }, set: tx.set.bind(tx), delete: tx.delete.bind(tx), update: tx.update.bind(tx),
      })),
    }});
    const sending = heldChat.send(mom, {ticket: ticket.token, targetUid: child, kind: 'text', text: 'Before clear'});
    await entered;
    const clearing = chat.clearHistory(child, {expectedGeneration: 0, epoch, familyId: fid, operationId: 'clear-one'});
    release();
    const [sent] = await Promise.all([sending, clearing]);
    assert.equal((await chat.states(child, {ids: [sent.message.id]})).messages.length, 0);
    assert.equal((await chat.states(mom, {ids: [sent.message.id]})).messages.length, 1);
    const nextTicket = (await chat.reserve(mom, {count: 1})).tickets[0];
    const next = await chat.send(mom, {ticket: nextTicket.token, targetUid: child, kind: 'text', text: 'After clear'});
    await chat.clearHistory(child, {expectedGeneration: 0, epoch, familyId: fid, operationId: 'clear-one'});
    assert.equal((await chat.states(child, {ids: [next.message.id]})).messages.length, 1);
    assert.equal((await chat.states(child, {ids: [next.message.id]})).messages[0].historyGeneration, 1);
  } finally { await store.terminate(); await deleteApp(app); }
});

test('SDK receipts preserve content, authenticate the recipient, and mark the index atomically', async () => {
  const projectId = `demo-chat-receipts-${process.pid}`;
  const app = initializeApp({projectId}, 'chat-sdk-receipts');
  const store = getFirestore(app);
  const env = await initializeTestEnvironment({projectId, firestore: {rules: fs.readFileSync('firestore.rules', 'utf8')}});
  const run = require('node:crypto').randomUUID();
  const fid = `chat-sdk-ack-family-${run}`, child = `chat-sdk-ack-child-${run}`, mom = `chat-sdk-ack-mom-${run}`;
  const chat = createChatService({store, signingKey: () => 'emulator-only-secret'});
  try {
    await store.doc(`families/${fid}`).set({childUid: child, memberUids: [child, mom], managerUids: [mom]});
    for (const [uid, role] of [[child, 'child'], [mom, 'managingCaregiver']]) {
      await store.doc(`users/${uid}/family/current`).set({familyId: fid, role});
      await store.doc(`families/${fid}/members/${uid}`).set({role, joinedAt: 1, invitationId: uid});
    }
    const ticket = (await chat.reserve(mom, {count: 1})).tickets[0];
    const google = {email_verified: true, firebase: {sign_in_provider: 'google.com'}};
    const db = env.authenticatedContext(child, google).firestore();
    const senderDb = env.authenticatedContext(mom, google).firestore();
    const {epoch} = await chat.getConfig(child, {});
    await store.doc(`families/${fid}/chatProfiles/${child}`).set({
      role: 'child', displayName: '', photoUrl: null, epoch, enabled: true,
    });
    const owner = hash(`${child}:${epoch}`);
    const inboxPath = `families/${fid}/chatInboxes/${owner}`;
    let unsubscribe;
    let timer;
    const changed = new Promise((resolve, reject) => {
      timer = setTimeout(() => reject(Error('No inbox snapshot received')), 5000);
      unsubscribe = onSnapshot(doc(db, inboxPath), snapshot => {
        if (snapshot.exists()) resolve(snapshot.data().messageVersion);
      }, reject);
    });
    const sending = chat.send(mom, {ticket: ticket.token, targetUid: child, kind: 'text', text: 'Hello'});
    const [{message}, signal] = await Promise.all([sending, changed]).finally(() => {
      clearTimeout(timer);
      unsubscribe?.();
    });
    assert.equal(signal, message.id);
    const page = client => query(collection(client, inboxPath, 'chatMessageIndex'),
      where('conversationId', '==', message.conversationId),
      where('ownHistoryGeneration', '==', 0),
      where('originalExpiresAt', '>', Date.now() + 5000),
      orderBy('sequence', 'desc'), orderBy('originalExpiresAt'), limit(50));
    assert.equal((await assertSucceeds(getDocs(page(db)))).docs[0].id, message.id);
    await assertFails(getDocs(page(senderDb)));
    await assertFails(getDocs(query(collection(db, inboxPath, 'chatMessageIndex'), limit(50))));
    assert.equal((await assertSucceeds(getDocs(query(collection(db, inboxPath, 'threads'), limit(30))))).docs[0].id, message.conversationId);
    await assertFails(getDoc(doc(senderDb, inboxPath)));
    await assertFails(setDoc(doc(db, inboxPath), {messageVersion: 'forged'}));
    const path = `families/${fid}/chat/${mom}/messages/${message.id}`;
    const legacyPath = `families/${fid}/chatMessages/${message.id}`;
    await assertFails(getDoc(doc(db, legacyPath)));
    const index = `families/${fid}/chatInboxes/${owner}/chatMessageIndex/${message.id}`;
    const ref = doc(db, path);
    const delivery = new FieldPath('receipts', child, 'deliveredAt');
    const read = new FieldPath('receipts', child, 'readAt');
    const senderOwner = hash(`${mom}:${message.participants[mom]}`);
    const senderSignalPath = `families/${fid}/chatInboxes/${senderOwner}`;
    const senderSignal = {receiptMessageId: message.id, receiptConversationId: mom, receiptVersion: serverTimestamp()};
    await assertSucceeds(getDoc(ref));
    await assertSucceeds(getDoc(doc(senderDb, path)));
    await assertFails(updateDoc(doc(senderDb, path), delivery, serverTimestamp()));
    await assertFails(updateDoc(ref, 'text', 'Edited'));
    await assertFails(setDoc(doc(db, senderSignalPath), senderSignal, {merge: true}));
    const deliveryBatch = writeBatch(db);
    deliveryBatch.update(ref, delivery, serverTimestamp());
    deliveryBatch.set(doc(db, senderSignalPath), senderSignal, {merge: true});
    await assertSucceeds(deliveryBatch.commit());
    assert.equal((await getDoc(doc(senderDb, senderSignalPath))).data().receiptMessageId, message.id);
    await assertFails(updateDoc(ref, delivery, serverTimestamp()));
    await assertFails(updateDoc(ref, read, serverTimestamp()));
    await assertFails(updateDoc(doc(db, index), {unread: false}));
    const batch = writeBatch(db);
    batch.update(ref, read, serverTimestamp());
    batch.update(doc(db, index), {unread: false});
    batch.set(doc(db, senderSignalPath), senderSignal, {merge: true});
    await assertSucceeds(batch.commit());
    const receipt = (await store.doc(path).get()).data().receipts[child];
    assert.ok(receipt.deliveredAt.toMillis() > 0);
    assert.ok(receipt.readAt.toMillis() >= receipt.deliveredAt.toMillis());
    assert.equal((await store.doc(index).get()).data().unread, false);
    const questions = doc(senderDb, `families/${fid}/chatShortcuts/questions`);
    const shortcuts = {items: [{id: 'question', label: 'Meal', text: 'Ready?', emoji: '🍎', answers: ['Yes']}], revision: 1};
    await assertSucceeds(setDoc(questions, shortcuts));
    await assertFails(setDoc(questions, shortcuts));
    await assertFails(setDoc(doc(db, `families/${fid}/chatShortcuts/${owner}`), shortcuts));
    const shortcutOrder = doc(senderDb, `families/${fid}/chatShortcutOrders/${senderOwner}`);
    await assertFails(setDoc(shortcutOrder, {ids: ['unknown'], revision: 1}));
    await assertSucceeds(setDoc(shortcutOrder, {ids: ['question'], revision: 1}));

    const preferences = doc(db, `familyChatAccounts/${child}`);
    const operationId = 'sdk-clear-history-001';
    const clear = doc(db, `families/${fid}/chatOperationReceipts/clear_${hash(`${child}:${operationId}`)}`);
    const mutation = {historyFamilyId: fid, historyEpoch: epoch, historyGeneration: 1};
    await assertFails(setDoc(preferences, {...mutation, historyGeneration: 2}, {merge: true}));
    await assertFails(setDoc(doc(senderDb, preferences.path), mutation, {merge: true}));
    const clearing = writeBatch(db);
    clearing.set(preferences, mutation, {merge: true});
    clearing.set(clear, {uid: child, epoch, operationId, expectedGeneration: 0, generation: 1,
      deleteAfter: new Date(Date.now() + DAY)});
    await assertSucceeds(clearing.commit());
    assert.equal((await assertSucceeds(getDoc(clear))).data().generation, 1);
    assert.equal((await chat.clearHistory(child, {familyId: fid, epoch, operationId, expectedGeneration: 0})).generation, 1);
    await assertFails(getDocs(page(db)));
    await assertFails(getDoc(ref));
    await assertSucceeds(getDoc(doc(senderDb, path)));
    const profilePath = `families/${fid}/chatProfiles/${child}`;
    const profile = (await assertSucceeds(getDoc(doc(senderDb, profilePath)))).data();
    assert.equal(profile.epoch, epoch);
    assert.equal('email' in profile, false);
    await assertFails(setDoc(preferences, {enabled: false, revision: 1, offGeneration: 1}, {merge: true}));
    const toggle = (enabled, revision, offGeneration) => {
      const batch = writeBatch(db);
      batch.set(preferences, {enabled, revision, offGeneration}, {merge: true});
      batch.set(doc(db, profilePath), {...profile, enabled});
      return batch.commit();
    };
    await assertFails(toggle(false, 1, 0));
    await assertSucceeds(toggle(false, 1, 1));
    assert.equal((await assertSucceeds(getDoc(doc(senderDb, profilePath)))).data().enabled, false);
    await assertFails(toggle(true, 2, 0));
    await assertSucceeds(toggle(true, 2, 1));
    const clockPath = `familyChatServerTime/${child}`;
    await assertFails(setDoc(doc(db, clockPath), {at: new Date(0)}));
    await assertFails(getDoc(doc(senderDb, clockPath)));
    await assertSucceeds(setDoc(doc(db, clockPath), {at: serverTimestamp()}));
    assert.ok((await getDoc(doc(db, clockPath))).data().at.toMillis() > 0);
    assert.equal((await getDoc(preferences)).data().historyGeneration, 1);
    const policyPath = `families/${fid}/chatConfig/current`;
    const cycle = {retention: 'day', enabled: true, revision: 1, offGeneration: 0,
      shortenings: [], cycleStartedAt: serverTimestamp(), retiredBefore: 0};
    await assertFails(setDoc(doc(db, policyPath), cycle));
    await assertSucceeds(setDoc(doc(senderDb, policyPath), cycle));
    const anchor = (await store.doc(policyPath).get()).data().cycleStartedAt.toMillis();
    const nextTicket = (await chat.reserve(mom, {count: 1})).tickets[0];
    const next = (await chat.send(mom, {ticket: nextTicket.token, targetUid: child, kind: 'text', text: 'Next'})).message;
    assert.equal(next.expiresAt, anchor + DAY);
    const later = createChatService({store, now: () => anchor + 60 * 60 * 1000, signingKey: () => 'emulator-only-secret'});
    const laterTicket = (await later.reserve(child, {count: 1})).tickets[0];
    const laterMessage = (await later.send(child, {ticket: laterTicket.token, targetUid: mom, kind: 'text', text: 'Later'})).message;
    assert.equal(laterMessage.expiresAt, next.expiresAt);
    const boundary = createChatService({store, now: () => anchor + DAY, signingKey: () => 'emulator-only-secret'});
    assert.deepEqual((await boundary.states(mom, {ids: [next.id, laterMessage.id]})).messages, []);
    assert.deepEqual((await boundary.states(child, {ids: [next.id, laterMessage.id]})).messages, []);

    const privateMessages = `families/${fid}/chat/${mom}/messages`;
    const directRef = doc(senderDb, `${privateMessages}/offline-sdk-message-0001`);
    const direct = {
      createdAt: serverTimestamp(),
      senderUid: mom, targetUid: child, conversationId: mom, caregiverEpoch: message.participants[mom],
      participants: message.participants,
      audience: [owner, senderOwner],
      unreadAudience: [owner],
      receipts: {[child]: {deliveredAt: null, readAt: null}},
      kind: 'text', text: 'Offline direct SDK', answers: [], replyTo: null,
      accountOffGeneration: 0, familyOffGeneration: 0,
    };
    const sendDirect = (ref, value, request, referenceCreatedAt = serverTimestamp()) => {
      const batch = writeBatch(senderDb);
      if (request) batch.set(doc(senderDb, request.path), request.data);
      batch.set(ref, value);
      batch.set(doc(senderDb, `families/${fid}/chatRetentionQueue/${mom}/pending/${ref.id}`), {
        conversationId: value.conversationId,
      });
      if (referenceCreatedAt !== null && value.targetUid !== 'family') {
        const {conversationId, audience, participants} = value;
        batch.set(doc(senderDb, `families/${fid}/privateChatMessageRefs/${ref.id}`), {
          conversationId, audience, participants, createdAt: referenceCreatedAt,
        });
      } else if (referenceCreatedAt !== null) {
        batch.set(doc(senderDb, `families/${fid}/chatRetentionRefs/${ref.id}`), {
          createdAt: referenceCreatedAt,
        });
      }
      batch.set(doc(senderDb, `familyNotificationEvents/chat:${fid}:${ref.id}`), {
        type: 'chat', familyId: fid, messageId: ref.id, senderUid: mom, conversationId: value.conversationId,
      });
      return batch.commit();
    };
    await assertFails(setDoc(directRef, direct));
    await assertFails(setDoc(doc(senderDb, `familyNotificationEvents/chat:${fid}:${directRef.id}`), {
      type: 'chat', familyId: fid, messageId: directRef.id, senderUid: mom, conversationId: mom,
    }));
    await assertFails(sendDirect(directRef, {...direct, senderUid: child}));
    await assertFails(sendDirect(directRef, direct, undefined, null));
    await assertFails(sendDirect(directRef, direct, undefined, Timestamp.fromMillis(0)));
    await disableNetwork(senderDb);
    let committed = false;
    const queued = sendDirect(directRef, direct).then(() => { committed = true; });
    await new Promise(resolve => setTimeout(resolve, 50));
    assert.equal(committed, false);
    await enableNetwork(senderDb);
    await assertSucceeds(queued);
    const cleanupRef = `families/${fid}/privateChatMessageRefs/${directRef.id}`;
    assert.deepEqual((await store.doc(cleanupRef).get()).data(), {
      conversationId: direct.conversationId, audience: direct.audience, participants: direct.participants,
      createdAt: (await store.doc(directRef.path).get()).data().createdAt,
    });
    await assertFails(getDoc(doc(db, cleanupRef)));
    const synced = await assertSucceeds(getDoc(doc(db, directRef.path)));
    assert.ok(synced.data().createdAt.toMillis() >= anchor);
    await assertFails(sendDirect(directRef, direct));
    const afterReplay = await assertSucceeds(getDoc(doc(db, directRef.path)));
    assert.equal(afterReplay.data().createdAt.toMillis(), synced.data().createdAt.toMillis());
    const directPage = (client, field = 'audience') => query(collection(client, privateMessages),
      where(field, 'array-contains', owner),
      where('caregiverEpoch', '==', message.participants[mom]),
      where('createdAt', '>=', Timestamp.fromMillis(anchor)), orderBy('createdAt'), limit(50));
    assert.deepEqual((await assertSucceeds(getDocs(directPage(db)))).docs.map(row => row.id), [directRef.id]);
    await assertFails(getDocs(directPage(senderDb)));
    assert.equal((await assertSucceeds(getDocs(directPage(db, 'unreadAudience')))).docs[0].id, directRef.id);
    const directAck = writeBatch(db);
    directAck.update(doc(db, directRef.path), delivery, serverTimestamp(), read, serverTimestamp(),
      'unreadAudience', arrayRemove(owner));
    directAck.set(doc(db, senderSignalPath), {receiptMessageId: directRef.id, receiptConversationId: mom, receiptVersion: serverTimestamp()}, {merge: true});
    await assertSucceeds(directAck.commit());
    assert.equal((await assertSucceeds(getDocs(directPage(db, 'unreadAudience')))).empty, true);
    await assertSucceeds(getDoc(directRef));
    await assertFails(setDoc(directRef, {...direct, text: 'Overwrite'}));
    const {kind, ...untyped} = direct;
    const untypedRef = doc(senderDb, `${privateMessages}/untyped-sdk-message-0001`);
    await assertSucceeds(sendDirect(untypedRef, untyped));
    assert.equal((await assertSucceeds(getDoc(doc(db, untypedRef.path)))).data().text, direct.text);
    const requestId = 'family-request-test-0001';
    const requestPath = `families/${fid}/requests/${requestId}`;
    const referenceRef = doc(senderDb, `families/${fid}/chat/family/messages/request_${requestId}`);
    const {caregiverEpoch, ...group} = direct;
    const reference = {...group, targetUid: 'family', conversationId: 'family', senderDisplayName: '',
      kind: 'familyRequest', text: '', requestId};
    await assertFails(sendDirect(referenceRef, reference));
    const request = {path: requestPath, data: {
      type: 'treatment', senderUid: mom, senderEpoch: message.participants[mom],
      recipientUid: child, recipientEpoch: message.participants[child],
      status: 'pending', createdAt: serverTimestamp(), expiresAt: new Date(Date.now() + 60000),
      details: {foodName: 'Juice', quantity: 1, unit: 'portion', carbohydrates: 10},
    }};
    await assertFails(sendDirect(referenceRef, {...direct, requestId}, request));
    await assertFails(sendDirect(referenceRef, reference, request, Timestamp.fromMillis(0)));
    await assertFails(sendDirect(referenceRef, reference, request, null));
    await assertSucceeds(sendDirect(referenceRef, reference, request));
    assert.equal((await assertSucceeds(getDoc(doc(db, requestPath)))).data().type, 'treatment');
    const card = (await assertSucceeds(getDoc(doc(db, referenceRef.path)))).data();
    assert.equal(card.requestId, requestId);
    assert.equal(card.conversationId, 'family');
    const retentionRefPath = `families/${fid}/chatRetentionRefs/${referenceRef.id}`;
    const retentionRef = (await store.doc(retentionRefPath).get()).data();
    assert.equal(retentionRef.createdAt.toMillis(), card.createdAt.toMillis());
    await assertFails(getDoc(doc(senderDb, retentionRefPath)));
    await assertFails(updateDoc(doc(senderDb, retentionRefPath), {createdAt: Timestamp.fromMillis(0)}));
    const expectedDeadline = Math.min(card.createdAt.toMillis() + DAY,
      anchor + (Math.floor(Math.max(0, card.createdAt.toMillis() - anchor) / DAY) + 1) * DAY);
    await assertSucceeds(updateDoc(doc(senderDb, referenceRef.path), {
      retentionDeleteAfter: new Date(expectedDeadline),
    }));
    await assertFails(updateDoc(doc(senderDb, referenceRef.path), {
      retentionDeleteAfter: new Date(expectedDeadline + 1),
    }));
    await assertFails(updateDoc(doc(senderDb, referenceRef.path), {text: 'Edited family message'}));
    await assertFails(deleteDoc(doc(senderDb, referenceRef.path)));
    await assertFails(deleteDoc(doc(senderDb, retentionRefPath)));
    await assertSucceeds(updateDoc(doc(senderDb, retentionRefPath), {
      retentionDeleteAfter: new Date(expectedDeadline),
    }));
    const progressPath = `families/${fid}/chatRetentionProgress/current`;
    const progress = {
      revision: cycle.revision, phase: 'deleteFamily',
      cursor: null, cursorCreatedAt: null,
    };
    await assertFails(setDoc(doc(db, progressPath), progress));
    await assertFails(setDoc(doc(senderDb, progressPath), {...progress, revision: cycle.revision - 1}));
    await assertSucceeds(setDoc(doc(senderDb, progressPath), progress));
    await assertFails(updateDoc(doc(senderDb, progressPath), {cursor: referenceRef.id}));
    await assertSucceeds(updateDoc(doc(senderDb, progressPath), {
      cursor: referenceRef.id, cursorCreatedAt: card.createdAt,
    }));
    const feelingFineId = 'feeling-fine-sdk-00001';
    const feelingFinePath = `families/${fid}/chat/family/messages/${feelingFineId}`;
    const feelingFine = writeBatch(db);
    feelingFine.set(doc(db, feelingFinePath), {
      ...group, senderUid: child, targetUid: 'family', conversationId: 'family',
      senderDisplayName: '', unreadAudience: [senderOwner], accountOffGeneration: 1,
      receipts: {[mom]: {deliveredAt: null, readAt: null}},
      kind: 'answer', text: 'Czuję się dobrze', replyTo: referenceRef.id,
    });
    feelingFine.set(doc(db, `families/${fid}/chatRetentionRefs/${feelingFineId}`), {
      createdAt: serverTimestamp(),
    });
    feelingFine.set(doc(db, `families/${fid}/chatRetentionQueue/${child}/pending/${feelingFineId}`), {
      conversationId: 'family',
    });
    feelingFine.set(doc(db, `familyNotificationEvents/chat:${fid}:${feelingFineId}`), {
      type: 'chat', familyId: fid, messageId: feelingFineId, senderUid: child, conversationId: 'family',
    });
    await assertSucceeds(feelingFine.commit());
    assert.equal((await assertSucceeds(getDoc(doc(senderDb, feelingFinePath)))).data().replyTo, referenceRef.id);
    assert.equal((await assertSucceeds(getDoc(doc(db, requestPath)))).data().status, 'pending');
    const groupReplyRef = doc(senderDb, `families/${fid}/chat/family/messages/group-reply-sdk-00001`);
    const groupReply = {...group, targetUid: 'family', conversationId: 'family',
      senderDisplayName: '', kind: 'text', text: 'Reply from notification', replyTo: referenceRef.id};
    await assertFails(sendDirect(groupReplyRef, {...groupReply, replyTo: directRef.id}));
    const expiredParent = 'expired-group-parent-01';
    await store.doc(`families/${fid}/chat/family/messages/${expiredParent}`).set({
      ...groupReply, createdAt: new Date(anchor - 2 * DAY), replyTo: null,
    });
    await assertFails(sendDirect(groupReplyRef, {...groupReply, replyTo: expiredParent}));
    await assertSucceeds(sendDirect(groupReplyRef, groupReply));
    assert.equal((await assertSucceeds(getDoc(doc(db, groupReplyRef.path)))).data().replyTo, referenceRef.id);
    const directReplyRef = doc(senderDb, `${privateMessages}/private-reply-sdk-0001`);
    await assertSucceeds(sendDirect(directReplyRef, {
      ...direct, text: 'Private reply', replyTo: directRef.id,
    }));
    assert.equal((await assertSucceeds(getDoc(doc(db, directReplyRef.path)))).data().replyTo, directRef.id);
    const questionRef = doc(senderDb, `${privateMessages}/private-question-sdk-01`);
    await assertSucceeds(sendDirect(questionRef, {
      ...direct, kind: 'question', text: 'Ready?', answers: ['Yes', 'Later'],
    }));
    const answerRef = doc(senderDb, `${privateMessages}/private-answer-sdk-001`);
    const answer = {...direct, kind: 'answer', text: 'Later', answerIndex: 1, replyTo: questionRef.id};
    await assertFails(sendDirect(answerRef, {...answer, answerIndex: 0}));
    await assertSucceeds(sendDirect(answerRef, answer));
    await assertFails(sendDirect(referenceRef, reference));
    const legacyRetry = doc(senderDb, `${privateMessages}/${next.id}`);
    await assertFails(sendDirect(legacyRetry, direct));
    await store.doc(legacyRetry.path).delete();
    await assertFails(sendDirect(legacyRetry, direct));

    const additionalCaregivers = ['one', 'two', 'three', 'four'];
    await store.doc(`families/${fid}`).update({
      memberUids: [child, mom, ...additionalCaregivers],
      managerUids: [mom, ...additionalCaregivers],
    });
    const participants = {...group.participants};
    for (const caregiver of additionalCaregivers) {
      await store.doc(`users/${caregiver}/family/current`).set({familyId: fid, role: 'managingCaregiver'});
      await store.doc(`families/${fid}/members/${caregiver}`).set({
        role: 'managingCaregiver', joinedAt: 1, invitationId: caregiver,
      });
      participants[caregiver] = hash(JSON.stringify([caregiver, 1]));
    }
    const secondaryDb = env.authenticatedContext('one', google).firestore();
    const outsiderDb = env.authenticatedContext('retention-outsider', google).firestore();
    const retentionRefs = collection(senderDb, `families/${fid}/chatRetentionRefs`);
    const privateRefs = collection(senderDb, `families/${fid}/privateChatMessageRefs`);
    assert.ok((await assertSucceeds(getDocs(query(retentionRefs, limit(40))))).docs.some(row => row.id === referenceRef.id));
    assert.ok((await assertSucceeds(getDocs(query(privateRefs, limit(40)))))
      .docs.length >= 1);
    await assertFails(getDoc(doc(senderDb, `families/${fid}/privateChatMessageRefs/${directRef.id}`)));
    await assertFails(updateDoc(doc(senderDb, `families/${fid}/privateChatMessageRefs/${directRef.id}`), {
      createdAt: Timestamp.fromMillis(0),
    }));
    for (const db of [secondaryDb, outsiderDb]) {
      await assertFails(getDocs(query(collection(db, `families/${fid}/chatRetentionRefs`), limit(40))));
      await assertFails(getDocs(query(collection(db, `families/${fid}/privateChatMessageRefs`), limit(40))));
    }
    const secondaryTicket = (await chat.reserve('one', {count: 1})).tickets[0];
    const secondaryMessage = (await chat.send('one', {
      ticket: secondaryTicket.token, targetUid: child, kind: 'text', text: 'Secondary private message',
    })).message;
    await assertSucceeds(getDoc(doc(secondaryDb, `families/${fid}/chat/one/messages/${secondaryMessage.id}`)));
    await assertFails(getDoc(doc(senderDb, `families/${fid}/chat/one/messages/${secondaryMessage.id}`)));
    const recipients = Object.keys(participants).filter(uid => uid !== mom);
    const fullGroupReplyRef = doc(senderDb, `families/${fid}/chat/family/messages/full-group-reply-sdk-01`);
    const fullGroupReply = {
      ...groupReply, participants,
      audience: Object.keys(participants).map(uid => hash(`${uid}:${participants[uid]}`)),
      unreadAudience: recipients.map(uid => hash(`${uid}:${participants[uid]}`)),
      receipts: Object.fromEntries(recipients.map(uid => [uid, {deliveredAt: null, readAt: null}])),
    };
    await assertSucceeds(sendDirect(fullGroupReplyRef, fullGroupReply));
    const fullGroupQuestion = doc(senderDb, `families/${fid}/chat/family/messages/full-group-question-01`);
    const choices = ['One', 'Two', 'Three', 'Four', 'Five', 'Six'];
    await assertSucceeds(sendDirect(fullGroupQuestion, {
      ...fullGroupReply, kind: 'question', text: 'Choose an option', answers: choices, replyTo: null,
    })).catch(error => { throw new Error('Full-family question failed', {cause: error}); });
    const fullGroupAnswer = doc(senderDb, `families/${fid}/chat/family/messages/full-group-answer-001`);
    await assertSucceeds(sendDirect(fullGroupAnswer, {
      ...fullGroupReply, kind: 'answer', text: choices[5], answerIndex: 5, replyTo: fullGroupQuestion.id,
    })).catch(error => { throw new Error('Full-family answer failed', {cause: error}); });
  } finally { await env.cleanup(); await store.terminate(); await deleteApp(app); }
});

test('real Firestore verification racing a held original send past ticket expiry never declares it unsent or creates a second message', async () => {
  const app = initializeApp({projectId: `demo-chat-outcome-${process.pid}`}, 'chat-send-outcome-race');
  const store = getFirestore(app);
  const fid = 'chat-send-race-family', child = 'send-race-child', mom = 'send-race-mom';
  let time = Date.now();
  const chat = createChatService({store, now: () => time, signingKey: () => 'emulator-only-secret'});
  try {
    await store.doc(`families/${fid}`).set({childUid: child, memberUids: [child, mom], managerUids: [mom]});
    for (const [uid, role] of [[child, 'child'], [mom, 'managingCaregiver']]) {
      await store.doc(`users/${uid}/family/current`).set({familyId: fid, role});
      await store.doc(`families/${fid}/members/${uid}`).set({role, joinedAt: 1, invitationId: uid});
    }
    const ticket = (await chat.reserve(mom, {count: 1})).tickets[0];
    const markerPath = `families/${fid}/chatOperationReceipts/${ticket.id}`;
    let enter, release;
    const entered = new Promise(resolve => { enter = resolve; });
    const released = new Promise(resolve => { release = resolve; });
    let held = false;
    const heldChat = createChatService({now: () => time, signingKey: () => 'emulator-only-secret', store: {
      doc: path => store.doc(path), collection: path => store.collection(path),
      runTransaction: action => store.runTransaction(tx => action({
        get: async ref => {
          const result = await tx.get(ref);
          if (ref.path === markerPath && !held) { held = true; enter(); await released; }
          return result;
        }, set: tx.set.bind(tx), delete: tx.delete.bind(tx), update: tx.update.bind(tx),
      })),
    }});
    const data = {ticket: ticket.token, targetUid: child, kind: 'text', text: 'Only one operation'};
    const original = heldChat.send(mom, data);
    await entered;
    time = ticket.expiresAt + 1;
    const verification = chat.send(mom, {...data, verifyOnly: true});
    // Register both rejection handlers before deliberately yielding: an honest
    // unknown outcome may arrive while the original transaction is still held.
    const settled = Promise.allSettled([original, verification]);
    // Let the competing transaction reach Firestore while the original is held.
    await new Promise(resolve => setTimeout(resolve, 50));
    release();
    const results = await settled;
    for (const result of results) {
      if (result.status === 'fulfilled') assert.equal(result.value.message.id, ticket.id);
      else assert.equal(result.reason.details?.reason, 'chat-send-outcome-unknown');
    }
    const rows = await store.collection(`families/${fid}/chatMessages`).get();
    assert.ok(rows.docs.length <= 1);
    if (rows.docs.length) assert.equal(rows.docs[0].id, ticket.id);
  } finally { await store.terminate(); await deleteApp(app); }
});

test('real Firestore compacts a legacy ledger under concurrent policy CAS without restoring expired messages', async () => {
  const app = initializeApp({projectId: `demo-chat-compaction-${process.pid}`}, 'chat-retention-compaction');
  const store = getFirestore(app);
  const fid = 'chat-compaction-family', child = 'chat-compaction-child', mom = 'chat-compaction-mom';
  let time = Date.now();
  const service = createChatService({store, now: () => time, signingKey: () => 'emulator-only-secret'});
  try {
    await store.doc(`families/${fid}`).set({childUid: child, memberUids: [child, mom], managerUids: [mom]});
    for (const [uid, role] of [[child, 'child'], [mom, 'managingCaregiver']]) {
      await store.doc(`users/${uid}/family/current`).set({familyId: fid, role});
      await store.doc(`families/${fid}/members/${uid}`).set({role, joinedAt: 1, invitationId: uid});
    }
    await service.configure(mom, {retention: 'unlimited', expectedRevision: 0});
    const ticket = (await service.reserve(mom, {count: 1})).tickets[0];
    const sent = await service.send(mom, {ticket: ticket.token, targetUid: child, kind: 'text', text: 'Expired body'});
    const shortenings = Array.from({length: 128}, (_, index) => ({revision: index + 2, days: [1, 7, 30][index % 3], at: time}));
    await store.doc(`families/${fid}/chatConfig/current`).set({enabled: true, retention: 'unlimited', revision: 129, offGeneration: 0, shortenings});
    const results = await Promise.allSettled([
      service.configure(mom, {retention: 'week', expectedRevision: 129}),
      service.configure(mom, {retention: 'month', expectedRevision: 129}),
    ]);
    assert.equal(results.filter(value => value.status === 'fulfilled').length, 1);
    assert.equal(results.find(value => value.status === 'rejected').reason.code, 'already-exists');
    const config = await service.getConfig(child, {});
    assert.equal(config.policy.revision, 130);
    assert.ok(config.policy.shortenings.length <= 3);
    time += 2 * DAY;
    assert.equal((await service.states(child, {ids: [sent.message.id]})).messages.length, 0);
    assert.equal((await service.fetch(child, {targetUid: mom, latest: true})).messages.length, 0);
  } finally { await store.terminate(); await deleteApp(app); }
});

test('real Firestore founder initialization races the first caregiver join without overwriting policy', async () => {
  process.env.PAIRING_HMAC_KEY = 'chat-founder-emulator-only';
  const app = initializeApp({projectId: `demo-chat-founder-${process.pid}`}, 'chat-founder-init');
  const store = getFirestore(app);
  const family = createFamilyService({store, auth: {getUser: async uid => ({emailVerified: true, providerData: [{providerId: 'google.com', displayName: uid, email: `${uid}@example.test`}]})}});
  const chat = createChatService({store, signingKey: () => 'emulator-only-secret'});
  try {
    const child = 'chat-founder-child', parent = 'chat-founder-parent';
    const invite = await family.createInvite(child, {});
    await family.requestJoin(parent, {inviteId: invite.id, token: invite.token});
    const [initialization, join] = await Promise.allSettled([
      chat.configure(child, {initializeIfAbsent: true, retention: 'day', expectedRevision: 0}),
      family.decide(child, {inviteId: invite.id, approve: true}),
    ]);
    assert.equal(join.status, 'fulfilled');
    let config = await chat.getConfig(parent, {});
    if (initialization.status === 'fulfilled') {
      assert.equal(initialization.value.initialized, true);
      assert.equal(config.policy.retention, 'day');
      assert.equal(config.policy.enabled, true);
      assert.equal(config.policy.offGeneration, 0);
    } else {
      assert.equal(initialization.reason.code, 'permission-denied');
      assert.equal(config.policyConfigured, false);
      assert.equal(config.policy.retention, 'week');
    }
    await chat.configure(parent, {retention: 'month', expectedRevision: config.policy.revision});
    assert.deepEqual(await chat.configure(child, {initializeIfAbsent: true, retention: 'day', expectedRevision: 0}), {ok: true, initialized: false});
    config = await chat.getConfig(parent, {});
    assert.equal(config.policy.retention, 'month');
  } finally { await store.terminate(); await deleteApp(app); }
});

test('real Firestore chat transactions deduplicate and deny direct client access', async () => {
  const projectId = `demo-chat-transactions-${process.pid}`;
  const app = initializeApp({projectId}, 'chat-transactions');
  const store = getFirestore(app);
  const fid = 'chat-transaction-family', child = 'chat-child', mom = 'chat-mom';
  const service = createChatService({store, signingKey: () => 'emulator-only-secret'});
  const env = await initializeTestEnvironment({projectId, firestore: {rules: fs.readFileSync('firestore.rules', 'utf8')}});
  try {
    await store.doc(`families/${fid}`).set({childUid: child, memberUids: [child, mom], managerUids: [mom]});
    for (const [uid, role] of [[child, 'child'], [mom, 'managingCaregiver']]) {
      await store.doc(`users/${uid}/family/current`).set({familyId: fid, role});
      await store.doc(`families/${fid}/members/${uid}`).set({role, joinedAt: 1, invitationId: uid});
    }
    const {tickets} = await service.reserve(mom, {count: 1});
    const data = {ticket: tickets[0].token, targetUid: child, kind: 'question', text: 'Przerwa?', answers: ['Tak']};
    const results = await Promise.all([service.send(mom, data), service.send(mom, data)]);
    assert.equal(results[0].message.id, results[1].message.id);
    const fetched = await service.fetch(child, {targetUid: mom, after: 0});
    assert.equal(fetched.messages.length, 1);
    await service.acknowledge(child, {messageId: fetched.messages[0].id, read: true});
    await service.acknowledgeBatch(child, {items: [{messageId: fetched.messages[0].id, read: true}, {messageId: 'unknown', read: false}]});
    assert.ok((await service.states(mom, {ids: [fetched.messages[0].id]})).messages[0].receipts[child].readAt);
    assert.equal((await service.fetch(child, {targetUid: mom, latest: true})).messages.length, 1);
    await service.saveShortcuts(mom, {items: [{id: 'meal', label: 'Posiłek', text: 'Masz śniadanie?', emoji: '🥪', answers: ['Mam']}], expectedRevision: 0});
    await service.orderShortcuts(mom, {ids: ['meal'], expectedRevision: 0});
    assert.equal((await service.shortcuts(mom, {})).items[0].id, 'meal');
    await service.saveShortcuts(child, {items: [{id: 'hi', label: 'Hej', text: 'Hej', emoji: '👋', answers: []}], expectedRevision: 0});
    const owner = uid => hash(`${uid}:${hash(JSON.stringify([uid, 1]))}`);
    const google = {email_verified: true, firebase: {sign_in_provider: 'google.com'}};
    const momDb = env.authenticatedContext(mom, google).firestore();
    const childDb = env.authenticatedContext(child, google).firestore();
    const questions = `families/${fid}/chatShortcuts/questions`;
    const privateReplies = `families/${fid}/chatShortcuts/${owner(child)}`;
    const privateOrder = `families/${fid}/chatShortcutOrders/${owner(mom)}`;
    const childInbox = `families/${fid}/chatInboxes/${owner(child)}`;
    const momInbox = `families/${fid}/chatInboxes/${owner(mom)}`;
    const messageId = fetched.messages[0].id;
    const childBody = `${childInbox}/messageBodies/${messageId}`;
    const momBody = `${momInbox}/messageBodies/${messageId}`;
    const direct = await service.fetch(child, {targetUid: mom, latest: true, firestoreBodies: true});
    assert.equal(direct.firestoreBodies, true);
    assert.equal(direct.messages[0].id, messageId);
    assert.equal(direct.messages[0].text, undefined);
    assert.equal(direct.messages[0].answers, undefined);
    assert.deepEqual((await assertSucceeds(getDoc(doc(childDb, childBody)))).data().body, {text: 'Przerwa?', answers: ['Tak']});
    assert.equal(await assertSucceeds(runTransaction(childDb, async tx => (await tx.get(doc(childDb, childBody))).data().body.text)), 'Przerwa?');
    await assertSucceeds(getDoc(doc(momDb, momBody)));
    await assertFails(getDoc(doc(childDb, momBody)));
    await assertFails(getDocs(collection(childDb, `${childInbox}/messageBodies`)));
    await assertFails(setDoc(doc(childDb, childBody), {body: {text: 'forged'}}));
    const momSettings = doc(momDb, `familyChatSettingsViews/${mom}`);
    const childSettings = doc(childDb, `familyChatSettingsViews/${child}`);
    assert.equal((await assertSucceeds(getDoc(momSettings))).exists(), false);
    await service.getConfig(mom, {refreshSettingsView: true});
    await service.getConfig(child, {refreshSettingsView: true});
    const published = (await assertSucceeds(getDoc(momSettings))).data();
    assert.equal(published.canManage, true);
    assert.deepEqual(Object.keys(published.account).sort(), ['enabled', 'offGeneration', 'revision']);
    assert.deepEqual(Object.keys(published.policy).sort(), ['enabled', 'offGeneration', 'retention', 'revision']);
    assert.equal((await assertSucceeds(getDoc(childSettings))).data().canManage, false);
    await assertFails(getDoc(doc(childDb, momSettings.path)));
    await assertFails(setDoc(momSettings, {canManage: true}));
    assert.equal((await assertSucceeds(getDoc(doc(momDb, questions)))).data().items[0].id, 'meal');
    assert.deepEqual((await assertSucceeds(getDoc(doc(momDb, privateOrder)))).data().ids, ['meal']);
    assert.equal((await assertSucceeds(getDoc(doc(childDb, privateReplies)))).data().items[0].id, 'hi');
    await assertFails(getDoc(doc(momDb, privateReplies)));
    await assertFails(getDoc(doc(childDb, privateOrder)));
    await assertFails(getDocs(collection(momDb, `families/${fid}/chatShortcuts`)));
    await assertFails(getDoc(doc(env.authenticatedContext(mom, {...google, email_verified: false}).firestore(), questions)));
    await store.doc(`familyChatAccounts/${mom}`).set({enabled: false});
    await assertFails(getDoc(doc(momDb, questions)));
    await assertFails(getDoc(momSettings));
    await service.getConfig(mom, {refreshSettingsView: true});
    assert.equal((await assertSucceeds(getDoc(momSettings))).data().account.enabled, false);
    await store.doc(`familyChatAccounts/${mom}`).delete();
    await store.doc(`families/${fid}/members/${mom}`).update({joinedAt: 2});
    await assertFails(getDoc(doc(momDb, privateOrder)));
    await assertFails(getDoc(doc(momDb, momBody)));
    await store.doc(`families/${fid}/members/${mom}`).update({joinedAt: 1});
    const legacyService = createChatService({store, now: () => Date.now() - 2 * DAY,
      signingKey: () => 'emulator-only-secret'});
    const legacyTicket = (await legacyService.reserve(mom, {count: 1})).tickets[0];
    const legacy = (await legacyService.send(mom, {ticket: legacyTicket.token, targetUid: child,
      kind: 'text', text: 'Legacy body'})).message;
    const legacyBody = `${childInbox}/messageBodies/${legacy.id}`;
    const legacyRef = store.doc(`families/${fid}/chatMessages/${legacy.id}`);
    const legacySource = (await legacyRef.get()).data();
    delete legacySource.clientBodyVersion;
    await legacyRef.set(legacySource);
    await store.doc(legacyBody).delete();
    const migrated = await service.states(child, {ids: [legacy.id], firestoreBodies: true});
    assert.equal(migrated.messages[0].text, undefined);
    assert.equal((await assertSucceeds(getDoc(doc(childDb, legacyBody)))).data().body.text, 'Legacy body');
    await service.configure(mom, {retention: 'day', expectedRevision: 0});
    await assertFails(getDoc(doc(childDb, legacyBody)));
    await assertFails(getDoc(childSettings));
    await service.getConfig(child, {refreshSettingsView: true});
    assert.equal((await assertSucceeds(getDoc(childSettings))).data().policy.retention, 'day');
    const pushes = [];
    const notifications = createChatNotifications({store, chat: service, messaging: {sendEachForMulticast: async message => { pushes.push(message); return {responses: [{success: true}]}; }}});
    const {familyId, epoch} = await service.getConfig(child, {});
    await store.doc(`familyPushDevices/${child}/slots/0`).set({
      familyId, epoch, chatPush: true, token: 'emulator-only-child-token',
      installationId: 'a'.repeat(43), counter: 1,
    });
    const jobId = hash(`${fid}:${fetched.messages[0].conversationId}:${fetched.messages[0].id}:${child}`);
    await Promise.allSettled([notifications.dispatch(jobId), notifications.dispatch(jobId)]);
    assert.equal(pushes.length, 1);
    assert.equal(pushes[0].data.messageId, fetched.messages[0].id);
    assert.ok((await service.fetch(mom, {targetUid: child, after: 0})).messages[0].receipts[child].readAt);
    const treatment = createChatTreatment({store, chat: service});
    const treatmentTicket = (await service.reserve(mom, {count: 1})).tickets[0];
    const instruction = (await service.send(mom, {ticket: treatmentTicket.token, targetUid: child,
      kind: 'lowTreatment', text: 'Untrusted description', treatment: {foodName: 'Apple', quantity: 1,
        unit: 'piece', gramsPerUnit: 100, carbsPer100g: 12, validUntil: Date.now() + WINDOW - 1000}})).message;
    const claimConfig = await service.getConfig(child, {});
    const claimData = {messageId: instruction.id, installationId: 'phone-one', proof: 'a'.repeat(43),
      authorization: {epoch: claimConfig.epoch, accountOffGeneration: claimConfig.account.offGeneration, familyOffGeneration: claimConfig.policy.offGeneration}};
    const claims = await Promise.allSettled([
      treatment.claim(child, claimData),
      treatment.claim(child, {...claimData, installationId: 'phone-two', proof: 'b'.repeat(43)}),
    ]);
    assert.equal(claims.filter(value => value.status === 'fulfilled').length, 1);
    const winner = claims.find(value => value.status === 'fulfilled').value;
    const proof = claims[0].status === 'fulfilled' ? claimData.proof : 'b'.repeat(43);
    await treatment.complete(child, {claimId: winner.claimId, proof});
    await service.clearHistory(child, {expectedGeneration: 0, epoch: claimConfig.epoch, familyId: fid, operationId: 'clear-body-test'});
    await assertFails(getDoc(doc(childDb, childBody)));
    await assertSucceeds(getDoc(doc(momDb, momBody)));
    for (const uid of [null, child, mom, 'chat-stranger']) {
      const db = uid ? env.authenticatedContext(uid, {email_verified: true, firebase: {sign_in_provider: 'google.com'}}).firestore() : env.unauthenticatedContext().firestore();
      for (const path of [`families/${fid}/chat/${mom}/messages/${fetched.messages[0].id}`, `families/${fid}/chatShortcuts/questions`, `families/${fid}/chatShortcutOrders/private`, `familyChatDevices/${hash('emulator-only-child-token')}`, `familyChatAccounts/${child}`, `familyChatNotificationJobs/job`, `familyChatTreatmentClaims/${winner.claimId}`]) {
        if (uid === mom && (path === questions || path.includes('/messages/'))
            || uid === child && path === `familyChatAccounts/${child}`) {
          await assertSucceeds(getDoc(doc(db, path)));
        } else {
          await assertFails(getDoc(doc(db, path)));
        }
        await assertFails(setDoc(doc(db, path), {text: 'forged'}));
      }
    }
  } finally {
    await env.cleanup();
    await deleteApp(app);
  }
});

test('primary manager may batch-delete a missing expired family message but not a live one', async () => {
  const projectId = `demo-chat-retention-missing-${process.pid}`;
  const app = initializeApp({projectId}, 'chat-retention-missing-message');
  const store = getFirestore(app);
  const env = await initializeTestEnvironment({
    projectId, firestore: {rules: fs.readFileSync('firestore.rules', 'utf8')},
  });
  const fid = 'retention-missing-family';
  const child = 'retention-missing-child';
  const manager = 'retention-missing-manager';
  const now = Date.now();
  const missingId = 'expired-missing-family-message';
  const liveId = 'live-family-message';
  const missingPath = `families/${fid}/chat/family/messages/${missingId}`;
  const livePath = `families/${fid}/chat/family/messages/${liveId}`;
  try {
    await store.doc(`families/${fid}`).set({
      childUid: child, memberUids: [child, manager], managerUids: [manager],
    });
    for (const [uid, role] of [[child, 'child'], [manager, 'managingCaregiver']]) {
      await store.doc(`users/${uid}/family/current`).set({familyId: fid, role});
      await store.doc(`families/${fid}/members/${uid}`).set({
        role, joinedAt: 1, invitationId: uid,
      });
    }
    await store.doc(`families/${fid}/chatConfig/current`).set({
      retention: 'day', revision: 1, cycleStartedAt: new Date(now),
    });
    await store.doc(`families/${fid}/chatRetentionRefs/${missingId}`).set({
      createdAt: new Date(now - 3 * DAY),
    });
    await store.doc(`families/${fid}/chatRetentionRefs/${liveId}`).set({
      createdAt: new Date(now),
    });
    await store.doc(livePath).set({
      senderUid: manager, targetUid: 'family', conversationId: 'family',
      createdAt: new Date(now),
    });

    const managerDb = env.authenticatedContext(manager, {
      email_verified: true, firebase: {sign_in_provider: 'google.com'},
    }).firestore();
    const missingDelete = writeBatch(managerDb);
    missingDelete.delete(doc(managerDb, missingPath));
    await assertSucceeds(missingDelete.commit());
    assert.equal((await store.doc(missingPath).get()).exists, false);

    const liveDelete = writeBatch(managerDb);
    liveDelete.delete(doc(managerDb, livePath));
    await assertFails(liveDelete.commit());
    assert.equal((await store.doc(livePath).get()).exists, true);
  } finally {
    await env.cleanup();
    await store.terminate();
    await deleteApp(app);
  }
});

test('new group and private messages require matching retention references', async () => {
  const projectId = `demo-chat-retention-reference-${process.pid}`;
  const app = initializeApp({projectId}, 'chat-retention-reference-create');
  const store = getFirestore(app);
  const env = await initializeTestEnvironment({
    projectId, firestore: {rules: fs.readFileSync('firestore.rules', 'utf8')},
  });
  const fid = 'retention-reference-family';
  const child = 'retention-reference-child';
  const manager = 'retention-reference-manager';
  try {
    await store.doc(`families/${fid}`).set({
      childUid: child, memberUids: [child, manager], managerUids: [manager],
    });
    for (const [uid, role] of [[child, 'child'], [manager, 'managingCaregiver']]) {
      await store.doc(`users/${uid}/family/current`).set({familyId: fid, role});
      await store.doc(`families/${fid}/members/${uid}`).set({
        role, joinedAt: 1, invitationId: uid,
      });
    }
    const config = await createChatService({
      store, signingKey: () => 'emulator-only-secret',
    }).getConfig(manager, {});
    const participants = Object.fromEntries(config.members.map(member => [member.uid, member.epoch]));
    const audience = Object.entries(participants).map(([uid, epoch]) => hash(`${uid}:${epoch}`));
    const recipients = Object.keys(participants).filter(uid => uid !== manager);
    const managerDb = env.authenticatedContext(manager, {
      email_verified: true, firebase: {sign_in_provider: 'google.com'},
    }).firestore();
    const makeMessage = (targetUid, conversationId, text) => ({
      createdAt: serverTimestamp(), senderUid: manager, targetUid, conversationId,
      ...(conversationId === 'family' ? {senderDisplayName: ''} : {caregiverEpoch: participants[manager]}),
      participants, audience,
      receipts: Object.fromEntries(recipients.map(uid => [uid, {deliveredAt: null, readAt: null}])),
      unreadAudience: recipients.map(uid => hash(`${uid}:${participants[uid]}`)),
      kind: 'text', text, answers: [], replyTo: null,
      accountOffGeneration: 0, familyOffGeneration: 0,
    });
    const send = (id, targetUid, conversationId, {includePending = true, includeReference = true, referenceCreatedAt = serverTimestamp()} = {}) => {
      const batch = writeBatch(managerDb);
      const path = `families/${fid}/chat/${conversationId}/messages/${id}`;
      const message = makeMessage(targetUid, conversationId, id);
      batch.set(doc(managerDb, path), message);
      if (includePending) {
        batch.set(doc(managerDb, `families/${fid}/chatRetentionQueue/${manager}/pending/${id}`), {
          conversationId,
        });
      }
      batch.set(doc(managerDb, `familyNotificationEvents/chat:${fid}:${id}`), {
        type: 'chat', familyId: fid, messageId: id, senderUid: manager, conversationId,
      });
      if (includeReference) {
        const reference = conversationId === 'family'
          ? {}
          : {conversationId, audience, participants};
        if (referenceCreatedAt !== 'omit') reference.createdAt = referenceCreatedAt;
        const collection = conversationId === 'family' ? 'chatRetentionRefs' : 'privateChatMessageRefs';
        batch.set(doc(managerDb, `families/${fid}/${collection}/${id}`), reference);
      }
      return batch.commit();
    };

    await assertFails(send('group-retention-no-ref-0001', 'family', 'family', {includeReference: false}));
    await assertFails(send('group-retention-no-job-0001', 'family', 'family', {includePending: false}));
    await assertFails(send('group-retention-no-time-0001', 'family', 'family', {referenceCreatedAt: 'omit'}));
    await assertFails(send('group-retention-mismatch-001', 'family', 'family', {
      referenceCreatedAt: Timestamp.fromMillis(0),
    }));
    await assertSucceeds(send('group-retention-valid-00001', 'family', 'family'));

    await assertFails(send('private-retention-no-ref-001', child, manager, {includeReference: false}));
    await assertFails(send('private-retention-no-job-001', child, manager, {includePending: false}));
    await assertFails(send('private-retention-no-time-001', child, manager, {referenceCreatedAt: 'omit'}));
    await assertFails(send('private-retention-mismatch-01', child, manager, {
      referenceCreatedAt: Timestamp.fromMillis(0),
    }));
    await assertSucceeds(send('private-retention-valid-0001', child, manager));
  } finally {
    await env.cleanup();
    await store.terminate();
    await deleteApp(app);
  }
});

test('a non-manager sender alone initializes matching TTL and clears their pending marker', async () => {
  const projectId = `demo-chat-retention-initial-${process.pid}`;
  const app = initializeApp({projectId}, 'chat-retention-initial-ttl');
  const store = getFirestore(app);
  const env = await initializeTestEnvironment({
    projectId, firestore: {rules: fs.readFileSync('firestore.rules', 'utf8')},
  });
  const fid = 'retention-initial-family';
  const child = 'retention-initial-child';
  const manager = 'retention-initial-primary';
  const secondary = 'retention-initial-secondary';
  const messageId = 'retention-initial-message-0001';
  const conversationId = secondary;
  const messagePath = `families/${fid}/chat/${conversationId}/messages/${messageId}`;
  const referencePath = `families/${fid}/privateChatMessageRefs/${messageId}`;
  const markerPath = `families/${fid}/chatRetentionQueue/${child}/pending/${messageId}`;
  const now = Date.now();
  const anchor = now - 1000;
  try {
    await store.doc(`families/${fid}`).set({
      childUid: child, memberUids: [child, manager, secondary],
      managerUids: [manager, secondary],
    });
    for (const [uid, role] of [
      [child, 'child'], [manager, 'managingCaregiver'], [secondary, 'managingCaregiver'],
    ]) {
      await store.doc(`users/${uid}/family/current`).set({familyId: fid, role});
      await store.doc(`families/${fid}/members/${uid}`).set({
        role, joinedAt: 1, invitationId: uid,
      });
    }
    await store.doc(`families/${fid}/chatConfig/current`).set({
      enabled: true, retention: 'day', revision: 1, offGeneration: 0,
      cycleStartedAt: new Date(anchor),
    });
    const config = await createChatService({
      store, signingKey: () => 'emulator-only-secret',
    }).getConfig(child, {});
    const participants = Object.fromEntries(config.members
      .filter(member => member.uid === child || member.uid === secondary)
      .map(member => [member.uid, member.epoch]));
    const audience = [
      hash(`${child}:${participants[child]}`),
      hash(`${secondary}:${participants[secondary]}`),
    ];
    const childDb = env.authenticatedContext(child, {
      email_verified: true, firebase: {sign_in_provider: 'google.com'},
    }).firestore();
    const secondaryDb = env.authenticatedContext(secondary, {
      email_verified: true, firebase: {sign_in_provider: 'google.com'},
    }).firestore();
    const message = {
      createdAt: serverTimestamp(), senderUid: child, targetUid: secondary,
      conversationId, caregiverEpoch: participants[secondary], participants, audience,
      receipts: {[secondary]: {deliveredAt: null, readAt: null}},
      unreadAudience: [hash(`${secondary}:${participants[secondary]}`)],
      kind: 'text', text: 'Retention setup', answers: [], replyTo: null,
      accountOffGeneration: 0, familyOffGeneration: 0,
    };
    const messageBatch = writeBatch(childDb);
    messageBatch.set(doc(childDb, messagePath), message);
    messageBatch.set(doc(childDb, referencePath), {
      conversationId, audience, participants, createdAt: serverTimestamp(),
    });
    messageBatch.set(doc(childDb, `familyNotificationEvents/chat:${fid}:${messageId}`), {
      type: 'chat', familyId: fid, messageId, senderUid: child, conversationId,
    });
    messageBatch.set(doc(childDb, markerPath), {conversationId});
    await assertSucceeds(messageBatch.commit());

    assert.equal((await assertSucceeds(getDoc(doc(childDb, markerPath)))).data().conversationId, conversationId);
    await assertFails(getDoc(doc(secondaryDb, markerPath)));
    await assertFails(deleteDoc(doc(childDb, markerPath)));
    assert.equal((await store.doc(markerPath).get()).exists, true);

    const savedMessage = (await store.doc(messagePath).get()).data();
    const elapsed = Math.max(0, savedMessage.createdAt.toMillis() - anchor);
    const deadline = Math.min(savedMessage.createdAt.toMillis() + DAY,
      anchor + elapsed - elapsed % DAY + DAY);
    const wrongTtl = writeBatch(childDb);
    wrongTtl.update(doc(childDb, messagePath), {retentionDeleteAfter: new Date(deadline + DAY)});
    wrongTtl.update(doc(childDb, referencePath), {retentionDeleteAfter: new Date(deadline + DAY)});
    wrongTtl.delete(doc(childDb, markerPath));
    await assertFails(wrongTtl.commit());
    await assertFails(updateDoc(doc(childDb, messagePath), {
      retentionDeleteAfter: new Date(deadline),
    }));
    await assertFails(runTransaction(secondaryDb, async transaction => {
      await transaction.get(doc(secondaryDb, messagePath));
      transaction.update(doc(secondaryDb, messagePath), {retentionDeleteAfter: new Date(deadline)});
      transaction.update(doc(secondaryDb, referencePath), {retentionDeleteAfter: new Date(deadline)});
      transaction.delete(doc(secondaryDb, markerPath));
    }));
    await assertSucceeds(runTransaction(childDb, async transaction => {
      const marker = await transaction.get(doc(childDb, markerPath));
      const currentMessage = await transaction.get(doc(childDb, messagePath));
      assert.equal(marker.exists(), true);
      assert.equal(currentMessage.exists(), true);
      transaction.update(doc(childDb, messagePath), {retentionDeleteAfter: new Date(deadline)});
      transaction.update(doc(childDb, referencePath), {retentionDeleteAfter: new Date(deadline)});
      transaction.delete(doc(childDb, markerPath));
    }));
    assert.equal((await store.doc(messagePath).get()).data().retentionDeleteAfter.toMillis(), deadline);
    assert.equal((await store.doc(referencePath).get()).data().retentionDeleteAfter.toMillis(), deadline);
    assert.equal((await store.doc(markerPath).get()).exists, false);
  } finally {
    await env.cleanup();
    await store.terminate();
    await deleteApp(app);
  }
});
