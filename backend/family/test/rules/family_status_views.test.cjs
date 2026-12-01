'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const {createHash} = require('node:crypto');
const {readFileSync} = require('node:fs');
const {resolve} = require('node:path');
const {assertFails, assertSucceeds, initializeTestEnvironment} = require('@firebase/rules-unit-testing');
const {doc, getDoc, serverTimestamp, setDoc, updateDoc, writeBatch, collection, getDocs, limit, orderBy, query, where, and, or, runTransaction} = require('firebase/firestore');

test('family request and chat card transaction succeeds with six active roster members', async () => {
  const environment = await initializeTestEnvironment({
    projectId: `demo-status-six-roster-${process.pid}`,
    firestore: {rules: readFileSync(resolve(__dirname, '../../firestore.rules'), 'utf8')},
  });
  const claims = {firebase: {sign_in_provider: 'google.com'}, email_verified: true};
  const familyId = 'status-six-family';
  const uids = ['status-six-child', 'status-six-parent', 'status-six-caregiver-2',
    'status-six-caregiver-3', 'status-six-caregiver-4', 'status-six-caregiver-5'];
  const epochFor = uid => createHash('sha256').update(JSON.stringify([uid, 1])).digest('hex');
  const hash = value => createHash('sha256').update(value).digest('hex');
  try {
    await environment.withSecurityRulesDisabled(async context => {
      const db = context.firestore();
      const managerUids = uids.slice(1);
      await setDoc(doc(db, `families/${familyId}`), {childUid: uids[0], memberUids: uids, managerUids});
      await Promise.all(uids.map((uid, index) => {
        const role = index === 0 ? 'child' : 'managingCaregiver';
        const invitationId = uid;
        return Promise.all([
          setDoc(doc(db, `users/${uid}/family/current`), {familyId, role}),
          setDoc(doc(db, `families/${familyId}/members/${uid}`), {role, joinedAt: 1, invitationId}),
        ]);
      }));
    });
    const parent = environment.authenticatedContext(uids[1], claims).firestore();
    const requestId = 'six-roster-request-01';
    const messageId = `request_${requestId}`;
    const epochMap = Object.fromEntries(uids.map(uid => [uid, epochFor(uid)]));
    const audience = uids.map(uid => hash(`${uid}:${epochMap[uid]}`));
    const recipients = uids.filter(uid => uid !== uids[1]);
    const requestPath = `families/${familyId}/requests/${requestId}`;
    const batch = writeBatch(parent);
    batch.set(doc(parent, requestPath), {
      type: 'treatment', senderUid: uids[1], senderEpoch: epochMap[uids[1]],
      recipientUid: uids[0], recipientEpoch: epochMap[uids[0]],
      createdAt: serverTimestamp(), expiresAt: new Date(Date.now() + 60_000),
      status: 'pending', details: {foodName: 'Juice', quantity: 1, unit: 'portion', carbohydrates: 10},
    });
    batch.set(doc(parent, `families/${familyId}/chat/family/messages/${messageId}`), {
      createdAt: serverTimestamp(), senderUid: uids[1], targetUid: 'family', conversationId: 'family',
      senderDisplayName: '', participants: epochMap, audience,
      unreadAudience: recipients.map(uid => hash(`${uid}:${epochMap[uid]}`)),
      receipts: Object.fromEntries(recipients.map(uid => [uid, {deliveredAt: null, readAt: null}])),
      kind: 'familyRequest', requestId, text: '', answers: [], replyTo: null,
      accountOffGeneration: 0, familyOffGeneration: 0,
    });
    batch.set(doc(parent, `families/${familyId}/chatRetentionRefs/${messageId}`), {createdAt: serverTimestamp()});
    batch.set(doc(parent, `families/${familyId}/chatRetentionQueue/${uids[1]}/pending/${messageId}`), {conversationId: 'family'});
    batch.set(doc(parent, `familyNotificationEvents/chat:${familyId}:${messageId}`), {
      type: 'chat', familyId, messageId, senderUid: uids[1], conversationId: 'family',
    });
    await assertSucceeds(batch.commit());
    await assertSucceeds(getDoc(doc(parent, requestPath)));
  } finally {
    await environment.cleanup();
  }
});

test('family metadata and requests are scoped to the current family roster', async () => {
  const environment = await initializeTestEnvironment({
    projectId: `demo-status-views-${process.pid}`,
    firestore: {rules: readFileSync(resolve(__dirname, '../../firestore.rules'), 'utf8')},
  });
  const claims = {firebase: {sign_in_provider: 'google.com'}, email_verified: true};
  try {
    await environment.withSecurityRulesDisabled(async context => {
      const db = context.firestore();
      await Promise.all([
        setDoc(doc(db, 'users/status-child/family/current'), {familyId: 'status-family', role: 'child'}),
        setDoc(doc(db, 'users/status-parent/family/current'), {familyId: 'status-family', role: 'managingCaregiver'}),
        setDoc(doc(db, 'families/status-family'), {childUid: 'status-child', memberUids: ['status-child', 'status-parent'], managerUids: ['status-parent']}),
        setDoc(doc(db, 'families/status-family/members/status-child'), {role: 'child'}),
        setDoc(doc(db, 'families/status-family/members/status-parent'), {role: 'managingCaregiver'}),
        setDoc(doc(db, 'familyStatusViews/status-parent'), {familyId: 'status-family', childUid: 'status-child', memberUids: ['status-child', 'status-parent'], members: [{id: 'status-child'}]}),
        setDoc(doc(db, 'familyStatusViews/status-candidate'), {members: [], joinState: 'pending'}),
      ]);
    });
    const parent = environment.authenticatedContext('status-parent', claims).firestore();
    const candidate = environment.authenticatedContext('status-candidate', claims).firestore();
    const child = environment.authenticatedContext('status-child', claims).firestore();
    const family = 'families/status-family';
    await assertSucceeds(getDoc(doc(parent, 'users/status-parent/family/current')));
    await assertSucceeds(getDoc(doc(child, 'users/status-child/family/current')));
    await assertSucceeds(getDoc(doc(candidate, 'users/status-candidate/family/current')));
    await assertSucceeds(getDoc(doc(parent, family)));
    await assertSucceeds(getDoc(doc(child, family)));
    await assertSucceeds(getDoc(doc(parent, `${family}/members/status-parent`)));
    await assertSucceeds(getDoc(doc(child, `${family}/members/status-child`)));
    await assertFails(getDoc(doc(candidate, family)));
    await assertFails(getDoc(doc(candidate, 'users/status-parent/family/current')));
    await assertFails(getDoc(doc(parent, `${family}/members/status-child`)));
    await assertFails(updateDoc(doc(parent, family), {managerUids: ['status-parent']}));
    const epoch = createHash('sha256').update('["",0]').digest('hex');
    const requestPath = `${family}/requests/treatment-request-01`;
    const treatment = {
      senderUid: 'status-parent', senderEpoch: epoch,
      recipientUid: 'status-child', recipientEpoch: epoch,
      createdAt: serverTimestamp(), expiresAt: new Date(Date.now() + 60000),
      status: 'pending', type: 'treatment',
      details: {foodName: 'Juice', quantity: 1, unit: 'portion', carbohydrates: 10},
    };
    await assertFails(setDoc(doc(child, requestPath), treatment));
    await assertFails(setDoc(doc(parent, requestPath), {...treatment, recipientEpoch: 'old'}));
    await assertFails(setDoc(doc(parent, requestPath), {...treatment, expiresAt: new Date(0)}));
    await assertFails(setDoc(doc(parent, requestPath), {...treatment, deleteAfter: new Date()}));
    await assertSucceeds(setDoc(doc(parent, requestPath), treatment));
    await assertSucceeds(getDoc(doc(child, requestPath)));
    await assertFails(getDoc(doc(candidate, requestPath)));
    await assertFails(updateDoc(doc(child, requestPath), {status: 'confirmed'}));
    const expire = {status: 'expired', resolvedAt: serverTimestamp()};
    await assertFails(updateDoc(doc(child, requestPath), expire));
    const expiredPath = `${family}/requests/treatment-expired-01`;
    const processingPath = `${family}/requests/treatment-processing-01`;
    const reserve = {
      status: 'processing', processingId: 'a'.repeat(64), processingQuantity: 1.5,
      processingAt: serverTimestamp(), accountOffGeneration: 0, familyOffGeneration: 0,
    };
    const declinedPath = `${family}/requests/treatment-declined-01`;
    const decline = {status: 'rejected', resolvedAt: serverTimestamp()};
    await assertSucceeds(setDoc(doc(parent, declinedPath), treatment));
    await assertFails(updateDoc(doc(parent, declinedPath), decline));
    await assertSucceeds(updateDoc(doc(child, declinedPath), decline));
    assert.equal((await getDoc(doc(parent, declinedPath))).data().status, 'rejected');
    await assertFails(updateDoc(doc(child, declinedPath), reserve));
    await environment.withSecurityRulesDisabled(async context => {
      const admin = context.firestore();
      const elapsed = {...treatment, expiresAt: new Date(0)};
      await setDoc(doc(admin, expiredPath), elapsed);
      await setDoc(doc(admin, processingPath), {...elapsed, ...reserve});
    });
    await assertFails(updateDoc(doc(parent, expiredPath), expire));
    await assertFails(updateDoc(doc(child, expiredPath), reserve));
    await assertFails(updateDoc(doc(child, processingPath), expire));
    await assertFails(updateDoc(doc(child, expiredPath), {...expire, expiresAt: new Date()}));
    await assertSucceeds(updateDoc(doc(child, expiredPath), expire));
    assert.equal((await getDoc(doc(child, expiredPath))).data().status, 'expired');
    await assertFails(updateDoc(doc(parent, requestPath), reserve));
    await assertSucceeds(updateDoc(doc(child, requestPath), reserve));
    await assertFails(updateDoc(doc(child, requestPath), {...reserve, processingId: 'b'.repeat(64)}));
    await assertFails(updateDoc(doc(child, requestPath), {
      status: 'confirmed', result: {quantity: 2}, resolvedAt: serverTimestamp(),
    }));
    await assertSucceeds(updateDoc(doc(child, requestPath), {
      status: 'confirmed', result: {quantity: 1.5}, resolvedAt: serverTimestamp(),
    }));
    await assertFails(updateDoc(doc(child, requestPath), reserve));
    await assertFails(updateDoc(doc(child, requestPath), {
      ...reserve, processingId: 'b'.repeat(64),
    }));

    await environment.withSecurityRulesDisabled(async context => {
      const admin = context.firestore();
      await Promise.all([
        setDoc(doc(admin, 'familyMealDecisionPreferences/status-parent'), {enabled: true}),
        setDoc(doc(admin, 'families/status-family/mirror/source'), {sourceId: 'source'}),
        setDoc(doc(admin, 'families/status-family/typedMirrorControls/source'), {
          enabled: true, consentRevision: 3, publisherEpoch: 'c'.repeat(32),
        }),
        setDoc(doc(admin, `${family}/entries/data/meals/1`), {
          kind: 'meals', id: '1', deleted: false, sourceId: 'source',
          consentRevision: 3, publisherEpoch: 'c'.repeat(32), changeToken: 'a'.repeat(32),
          payload: {purpose: 'meal', status: 'planned'},
        }),
      ]);
    });
    const decisionPath = `${family}/requests/meal-decision-sdk-01`;
    const decision = {
      senderUid: 'status-child', senderEpoch: epoch,
      recipientUid: 'status-parent', recipientEpoch: epoch,
      createdAt: serverTimestamp(), expiresAt: new Date(Date.now() + 60000),
      type: 'mealDecision', status: 'pending',
      details: {mealId: 1, mealMirrorId: '1', mealName: 'Dinner', sourceId: 'source',
        mealChangeToken: 'a'.repeat(32), mirrorConsentRevision: 3},
    };
    await assertFails(setDoc(doc(child, decisionPath), {...decision, details: {...decision.details, mealRevision: 6}}));
    const messageId = 'request_meal-decision-sdk-01';
    const hash = text => createHash('sha256').update(text).digest('hex');
    const createDecision = writeBatch(child);
    createDecision.set(doc(child, decisionPath), decision);
    createDecision.set(doc(child, `${family}/chat/family/messages/${messageId}`), {
      createdAt: serverTimestamp(), senderUid: 'status-child', targetUid: 'family',
      conversationId: 'family',
      senderDisplayName: '',
      participants: {'status-child': epoch, 'status-parent': epoch},
      audience: [hash(`status-child:${epoch}`), hash(`status-parent:${epoch}`)],
      unreadAudience: [hash(`status-parent:${epoch}`)],
      receipts: {'status-parent': {deliveredAt: null, readAt: null}},
      kind: 'familyRequest', requestId: 'meal-decision-sdk-01', text: '', answers: [], replyTo: null,
      accountOffGeneration: 0, familyOffGeneration: 0,
    });
    createDecision.set(doc(child, `${family}/chatRetentionRefs/${messageId}`), {
      createdAt: serverTimestamp(),
    });
    createDecision.set(doc(child, `${family}/chatRetentionQueue/status-child/pending/${messageId}`), {
      conversationId: 'family',
    });
    createDecision.set(doc(child, `familyNotificationEvents/chat:status-family:${messageId}`), {
      type: 'chat', familyId: 'status-family', messageId, senderUid: 'status-child', conversationId: 'family',
    });
    await assertSucceeds(createDecision.commit());
    await assertFails(getDoc(doc(candidate, decisionPath)));
    const answer = {
      status: 'answered', resolvedAt: serverTimestamp(),
      result: {answer: 'insulinThenWait', message: '', minutes: 10},
    };
    const inbox = query(collection(parent, `${family}/requests`),
      where('type', '==', 'mealDecision'), where('recipientUid', '==', 'status-parent'),
      where('recipientEpoch', '==', epoch), orderBy('createdAt', 'desc'), limit(50));
    assert.equal((await assertSucceeds(getDocs(inbox))).size, 1);
    const respond = (db, result) => {
      const batch = writeBatch(db);
      batch.update(doc(db, decisionPath), result);
      batch.set(doc(db, 'familyNotificationEvents/decision-response:status-family:meal-decision-sdk-01'), {
        type: 'decisionResponse', familyId: 'status-family', requestId: 'meal-decision-sdk-01',
      });
      return batch.commit();
    };
    await assertFails(respond(child, answer));
    await assertFails(respond(parent, {...answer, result: {...answer.result, minutes: 0}}));
    await assertFails(updateDoc(doc(parent, decisionPath), answer));
    await assertSucceeds(respond(parent, answer));
    const accept = {status: 'processing', processingId: 'a'.repeat(32), processingAt: serverTimestamp()};
    await assertFails(updateDoc(doc(parent, decisionPath), accept));
    await assertSucceeds(updateDoc(doc(child, decisionPath), accept));
    await assertFails(updateDoc(doc(child, decisionPath), {...accept, processingId: 'b'.repeat(32)}));
    await assertSucceeds(updateDoc(doc(child, decisionPath), {status: 'accepted', resolvedAt: serverTimestamp()}));

    const typedRequestId = 'meal-decision-typed-01';
    const typedPath = `${family}/requests/${typedRequestId}`;
    const mirrorId = 'draft_0123456789abcdefghij';
    const mealPath = `families/status-family/entries/data/meals/${mirrorId}`;
    const token = 'a'.repeat(32);
    const publish = (changeToken, consentRevision = 3) =>
      environment.withSecurityRulesDisabled(async context => {
        const admin = context.firestore();
        const batch = writeBatch(admin);
        batch.set(doc(admin, 'families/status-family/typedMirrorControls/source'), {
          enabled: true, consentRevision, publisherEpoch: 'c'.repeat(32),
        });
        batch.set(doc(admin, mealPath), {
          kind: 'meals', id: '2', deleted: false, sourceId: 'source',
          consentRevision, publisherEpoch: 'c'.repeat(32), changeToken,
          payload: {purpose: 'meal', status: 'planned'},
        });
        await batch.commit();
      });
    await publish(token);
    const typedDetails = {
      mealId: 2, mealName: 'Dinner', mealMirrorId: mirrorId, sourceId: 'source',
      mealChangeToken: token, mirrorConsentRevision: 3,
    };
    const createTyped = details => {
      const batch = writeBatch(child);
      const typedMessageId = `request_${typedRequestId}`;
      batch.set(doc(child, typedPath), {
        ...decision, details, eligibleCaregiverKeys: [`status-parent:${epoch}`],
      });
      batch.set(doc(child, `${family}/chat/family/messages/${typedMessageId}`), {
        createdAt: serverTimestamp(), senderUid: 'status-child', targetUid: 'family',
        conversationId: 'family', participants: {'status-child': epoch, 'status-parent': epoch},
        senderDisplayName: '',
        audience: [hash(`status-child:${epoch}`), hash(`status-parent:${epoch}`)],
        unreadAudience: [hash(`status-parent:${epoch}`)],
        receipts: {'status-parent': {deliveredAt: null, readAt: null}},
        kind: 'familyRequest', requestId: typedRequestId, text: '', answers: [], replyTo: null,
        accountOffGeneration: 0, familyOffGeneration: 0,
      });
      batch.set(doc(child, `${family}/chatRetentionRefs/${typedMessageId}`), {
        createdAt: serverTimestamp(),
      });
      batch.set(doc(child, `${family}/chatRetentionQueue/status-child/pending/${typedMessageId}`), {
        conversationId: 'family',
      });
      batch.set(doc(child, `familyNotificationEvents/chat:status-family:${typedMessageId}`), {
        type: 'chat', familyId: 'status-family', messageId: typedMessageId, senderUid: 'status-child',
        conversationId: 'family',
      });
      return batch.commit();
    };
    await assertFails(createTyped({...typedDetails, mealChangeToken: 'b'.repeat(32)}));
    await assertFails(createTyped({...typedDetails, mirrorConsentRevision: 2}));
    await assertSucceeds(createTyped(typedDetails));
    const contextMeal = query(collection(parent, 'families/status-family/entries/data/meals'),
      where('sourceId', '==', 'source'), where('consentRevision', '==', 3),
      where('deleted', '==', false), where('kind', '==', 'meals'),
      where('id', '==', '2'), limit(2));
    const contextRows = await assertSucceeds(getDocs(contextMeal));
    assert.equal(contextRows.docs[0].id, mirrorId);
    assert.equal(contextRows.docs[0].data().changeToken, token);
    await assertSucceeds(updateDoc(doc(parent, typedPath), {
      claimedByUid: 'status-parent', claimedByEpoch: epoch,
    }));
    const respondTyped = () => {
      const batch = writeBatch(parent);
      batch.update(doc(parent, typedPath), {
        ...answer, result: {answer: 'deferMeal', message: '', minutes: 15},
      });
      batch.set(doc(parent, `familyNotificationEvents/decision-response:status-family:${typedRequestId}`), {
        type: 'decisionResponse', familyId: 'status-family', requestId: typedRequestId,
      });
      return batch.commit();
    };
    await publish('b'.repeat(32));
    await assertFails(respondTyped());
    await publish(token);
    await assertSucceeds(respondTyped());
    await publish(token, 4);
    await assertFails(updateDoc(doc(child, typedPath), accept));
    await publish(token);
    await assertSucceeds(updateDoc(doc(child, typedPath), accept));
    // The accepted deferral changes the meal before the child acknowledges it.
    await publish('b'.repeat(32));
    await assertSucceeds(updateDoc(doc(child, typedPath), {
      status: 'accepted', resolvedAt: serverTimestamp(),
    }));

    await assertFails(getDoc(doc(parent, 'familyStatusViews/status-parent')));
    await assertFails(getDoc(doc(candidate, 'familyStatusViews/status-candidate')));
    await assertFails(getDoc(doc(child, 'familyStatusViews/status-child')));
    await assertFails(getDoc(doc(candidate, 'familyStatusViews/status-parent')));
    await assertFails(setDoc(doc(parent, 'familyStatusViews/status-parent'), {members: []}));
    await environment.withSecurityRulesDisabled(async context => {
      const admin = context.firestore();
      await Promise.all([
        setDoc(doc(admin, 'users/status-second/family/current'), {familyId: 'status-family', role: 'managingCaregiver'}),
        setDoc(doc(admin, `${family}/members/status-second`), {role: 'managingCaregiver'}),
        updateDoc(doc(admin, family), {memberUids: ['status-child', 'status-parent', 'status-second'], managerUids: ['status-parent', 'status-second']}),
      ]);
    });
    const second = environment.authenticatedContext('status-second', claims).firestore();
    await assertFails(setDoc(doc(parent, 'familyMealDecisionPreferences/status-second'), {enabled: true}));
    await assertSucceeds(setDoc(doc(second, 'familyMealDecisionPreferences/status-second'), {enabled: true}));
    const sharedId = 'meal-decision-shared-01';
    const sharedPath = `${family}/requests/${sharedId}`;
    await assertSucceeds(setDoc(doc(child, sharedPath), {
      ...decision, eligibleCaregiverKeys: [`status-parent:${epoch}`, `status-second:${epoch}`],
    }));
    const singleId = 'meal-decision-single-decline';
    const singlePath = `${family}/requests/${singleId}`;
    await assertSucceeds(setDoc(doc(child, singlePath), {
      ...decision, eligibleCaregiverKeys: [`status-parent:${epoch}`],
    }));
    const declineUnclaimed = (db, path, requestId) => {
      const batch = writeBatch(db);
      batch.update(doc(db, path), {
        status: 'rejected', resolvedAt: serverTimestamp(),
        claimedByUid: 'status-parent', claimedByEpoch: epoch,
      });
      batch.set(doc(db, `familyNotificationEvents/decision-response:status-family:${requestId}`), {
        type: 'decisionResponse', familyId: 'status-family', requestId,
      });
      return batch.commit();
    };
    await assertFails(declineUnclaimed(second, singlePath, singleId));
    await assertFails(declineUnclaimed(parent, sharedPath, sharedId));
    await assertSucceeds(declineUnclaimed(parent, singlePath, singleId));
    assert.equal((await assertSucceeds(getDoc(doc(child, singlePath)))).get('status'), 'rejected');
    const sharedInbox = query(collection(second, `${family}/requests`), and(where('type', '==', 'mealDecision'),
      or(and(where('recipientUid', '==', 'status-second'), where('recipientEpoch', '==', epoch)),
        where('eligibleCaregiverKeys', 'array-contains', `status-second:${epoch}`))),
      orderBy('createdAt', 'desc'), limit(50));
    assert.equal((await assertSucceeds(getDocs(sharedInbox))).size, 1);
    await assertFails(getDoc(doc(candidate, sharedPath)));
    const take = (db, uid) => runTransaction(db, async tx => {
      const ref = doc(db, sharedPath);
      if ((await tx.get(ref)).data().claimedByUid != null) throw new Error('Already claimed');
      tx.update(ref, {claimedByUid: uid, claimedByEpoch: epoch});
    });
    const contenders = [[parent, 'status-parent'], [second, 'status-second']];
    const attempts = await Promise.allSettled(contenders.map(([db, uid]) => take(db, uid)));
    assert.equal(attempts.filter(attempt => attempt.status === 'fulfilled').length, 1);
    const winnerIndex = attempts.findIndex(attempt => attempt.status === 'fulfilled');
    const [winner, winnerUid] = contenders[winnerIndex];
    const [other, otherUid] = contenders[1 - winnerIndex];
    const transfer = {claimedByUid: otherUid, claimedByEpoch: epoch, handoverFromUid: winnerUid};
    await assertFails(updateDoc(doc(other, sharedPath), transfer));
    await assertFails(updateDoc(doc(winner, sharedPath), {...transfer, handoverFromUid: otherUid}));
    await assertSucceeds(updateDoc(doc(winner, sharedPath), transfer));
    const transferred = (await assertSucceeds(getDoc(doc(other, sharedPath)))).data();
    assert.equal(transferred.claimedByUid, otherUid);
    assert.equal(transferred.claimedByEpoch, epoch);
    assert.equal(transferred.handoverFromUid, winnerUid);
    const respondShared = db => {
      const batch = writeBatch(db);
      batch.update(doc(db, sharedPath), answer);
      batch.set(doc(db, `familyNotificationEvents/decision-response:status-family:${sharedId}`,), {
        type: 'decisionResponse', familyId: 'status-family', requestId: sharedId,
      });
      return batch.commit();
    };
    await assertFails(respondShared(winner));
    await assertSucceeds(respondShared(other));
    await assertFails(updateDoc(doc(other, sharedPath), {
      claimedByUid: winnerUid, claimedByEpoch: epoch, handoverFromUid: otherUid,
    }));

    await environment.withSecurityRulesDisabled(context =>
      updateDoc(doc(context.firestore(), 'families/status-family'), {memberUids: ['status-child'], managerUids: []}));
    await assertFails(getDoc(doc(parent, requestPath)));
    await assertFails(getDoc(doc(parent, family)));
    await assertFails(getDoc(doc(parent, `${family}/members/status-parent`)));
    await assertFails(getDoc(doc(parent, 'familyStatusViews/status-parent')));
  } finally {
    await environment.cleanup();
  }
});
