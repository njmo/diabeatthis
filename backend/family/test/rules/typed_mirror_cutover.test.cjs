'use strict';

const assert = require('node:assert/strict');
const {readFileSync} = require('node:fs');
const {resolve} = require('node:path');
const test = require('node:test');
const {deleteApp, initializeApp} = require('firebase-admin/app');
const {getFirestore} = require('firebase-admin/firestore');
const {assertFails, assertSucceeds: assertRulesSucceeds, initializeTestEnvironment} = require('@firebase/rules-unit-testing');
async function assertSucceeds(operation) {
  const callsite = new Error('Expected authorized mirror operation to succeed');
  try { return await assertRulesSucceeds(operation); }
  catch (error) { callsite.message += `: ${error.message}`; throw callsite; }
}
const {deleteDoc, doc, getDoc, runTransaction, serverTimestamp, setDoc, updateDoc, writeBatch} = require('firebase/firestore');
const {collection, documentId, getCountFromServer, getDocs, limit, onSnapshot, orderBy, query, startAfter, where} = require('firebase/firestore');
const {createFamilyService} = require('../../common/family_service.cjs');

process.env.PAIRING_HMAC_KEY = 'typed-cutover-pairing-test-secret';

for (const duringPairing of [true, false]) {
test(`the first typed export respects grant closure (consent during pairing: ${duringPairing})`, async () => {
  const projectId = `demo-typed-cutover-${process.pid}-${duringPairing}`;
  const environment = await initializeTestEnvironment({
    projectId,
    firestore: {rules: readFileSync(resolve(__dirname, '../../firestore.rules'), 'utf8')},
  });
  const claims = {firebase: {sign_in_provider: 'google.com'}, email_verified: true};
  const admin = initializeApp({projectId}, projectId);
  const store = getFirestore(admin);
  const service = createFamilyService({
    store,
    auth: {getUser: async uid => ({
      emailVerified: true, providerData: [{providerId: 'google.com', displayName: uid}],
    })},
  });
  const sourceId = 'a'.repeat(32);
  const publisherEpoch = 'b'.repeat(32);
  let entries;
  let path;
  const mirrorConsent = {sourceId, consentRevision: 1, publisherEpoch};
  const grant = {...mirrorConsent, enabled: true};
  const payload = {id: 1, name: 'Spoon', unit_hint: 'unit'};
  const record = {
    kind: 'portions', id: '1', sourceId, consentRevision: 1,
    publisherEpoch, deleted: false, payload,
  };
  try {
    const invite = await service.createInvite('child', {});
    const family = `families/${(await store.doc('users/child/family/current').get()).data().familyId}`;
    const control = `${family}/typedMirrorControls/${sourceId}`;
    const source = `${family}/mirror/source`;
    await service.requestJoin('parent', {inviteId: invite.id, token: invite.token});
    const child = environment.authenticatedContext('child', claims).firestore();
    const parent = environment.authenticatedContext('parent', claims).firestore();
    const outsider = environment.authenticatedContext('outsider', claims).firestore();
    const legacy = 'userData/child/portions/1';
    await assertFails(setDoc(doc(child, legacy), record));
    await assertFails(setDoc(doc(child, control), grant));
    await assertFails(setDoc(doc(child, source), {ownerUid: 'child', sourceId, sequence: 0}));
    await assertFails(getDoc(doc(parent, source)));
    await service.decide('child', {inviteId: invite.id, approve: true,
      ...(duringPairing ? {mirrorConsent} : {})});
    if (!duringPairing) {
      const sourceData = {ownerUid: 'child', sourceId, sequence: 0};
      assert.equal((await assertSucceeds(getDoc(doc(child, source)))).exists(), false);
      assert.equal((await assertSucceeds(getDoc(doc(child, control)))).exists(), false);
      const initialize = (db, data = grant) => {
        const batch = writeBatch(db);
        batch.set(doc(db, source), sourceData);
        batch.set(doc(db, control), data);
        return batch.commit();
      };
      await assertFails(initialize(parent));
      await assertFails(initialize(child, {...grant, enabled: false}));
      await assertSucceeds(initialize(child));
      await assertFails(initialize(child, {...grant, publisherEpoch: 'c'.repeat(32)}));
    }
    entries = `${family}/entries/data`;
    path = `${entries}/portions/1`;
    await assertFails(setDoc(doc(child, legacy), record));
    assert.deepEqual((await assertSucceeds(getDoc(doc(child, control)))).data(), grant);
    assert.deepEqual((await assertSucceeds(getDoc(doc(parent, source)))).data(),
      {ownerUid: 'child', sourceId, sequence: 0});
    await service.createInvite('outsider', {});
    await assertFails(getDoc(doc(outsider, source)));
    await assertFails(getDoc(doc(outsider, control)));
    await assertFails(setDoc(doc(parent, path), record));
    await assertSucceeds(setDoc(doc(child, path), record));
    const published = await assertSucceeds(getDoc(doc(parent, path)));
    assert.deepEqual(published.data().payload, payload);
    const countPortions = revision => getCountFromServer(query(
      collection(parent, `${entries}/portions`), where('kind', '==', 'portions'),
      where('sourceId', '==', sourceId), where('consentRevision', '==', revision),
      where('deleted', '==', false), orderBy(documentId()), limit(200),
    ));
    assert.equal((await assertSucceeds(countPortions(1))).data().count, 1);
    const activityPath = `${entries}/activities/1`;
    const activity = {
      ...record, kind: 'activities', changeToken: 'd'.repeat(32),
      payload: {id: 1, name: 'Cutover activity', percentage_pre: 90,
        percentage_post: 90, duration_minutes: 30, created_at: 1},
    };
    await assertFails(setDoc(doc(child, activityPath), {...activity, changeToken: 'wrong'}));
    await assertSucceeds(setDoc(doc(child, activityPath), activity));
    assert.equal((await assertSucceeds(getDoc(doc(parent, activityPath)))).data().changeToken,
      activity.changeToken);
    const activityEditPath = `${entries}/activities/draft_98765432109876543210`;
    const edit = {
      id: null, authorUid: 'parent', sourceId, consentRevision: 1, kind: 'activities',
      payload: {
        activity: {name: 'Renamed activity', percentagePre: 90, percentagePost: 90, durationMinutes: 30},
        edit: {id: 1, mirrorId: '1', changeToken: activity.changeToken},
      },
    };
    await assertFails(setDoc(doc(outsider, activityEditPath), {...edit, authorUid: 'outsider'}));
    await assertFails(setDoc(doc(parent, activityEditPath), {
      ...edit, payload: {...edit.payload, edit: {...edit.payload.edit, changeToken: 'e'.repeat(32)}},
    }));
    await assertSucceeds(setDoc(doc(parent, activityEditPath), edit));
    await assertSucceeds(setDoc(doc(child, activityEditPath), {...edit, id: 1}));

    // The caregiver inbox must page through every current draft and ignore
    // another publisher's drafts, while the first page still exists.
    const inboxCollection = `${entries}/activities`;
    const inboxBatch = store.batch();
    for (let index = 0; index < 51; index++) {
      const suffix = String(index).padStart(20, '0');
      inboxBatch.set(store.doc(`${inboxCollection}/draft_${suffix}`), {
        id: null, authorUid: 'parent', sourceId, consentRevision: 1,
        kind: 'activities', payload: {name: `Inbox ${index}`, percentagePre: 90,
          percentagePost: 90, durationMinutes: 30},
      });
    }
    inboxBatch.set(store.doc(`${inboxCollection}/draft_${'9'.repeat(20)}`), {
      id: null, authorUid: 'parent', sourceId: 'c'.repeat(32), consentRevision: 1,
      kind: 'activities', payload: {name: 'Other source', percentagePre: 90,
        percentagePost: 90, durationMinutes: 30},
    });
    await inboxBatch.commit();
    const inboxQuery = query(collection(child, inboxCollection),
      where('sourceId', '==', sourceId), where('consentRevision', '==', 1),
      where('id', '==', null), orderBy(documentId()), limit(50));
    const inboxFirstPage = await assertSucceeds(getDocs(inboxQuery));
    assert.equal(inboxFirstPage.size, 50);
    const inboxSecondPage = await assertSucceeds(getDocs(query(
      collection(child, inboxCollection), where('sourceId', '==', sourceId),
      where('consentRevision', '==', 1), where('id', '==', null),
      orderBy(documentId()), startAfter(inboxFirstPage.docs.at(-1).id), limit(50))));
    assert.deepEqual(inboxSecondPage.docs.map(row => row.id), [`draft_${String(50).padStart(20, '0')}`]);

    const schedulePath = `${entries}/activitySchedules/1`;
    const schedule = {...activity, kind: 'activitySchedules', payload: {
      id: 1, activity_id: 1, weekdays: '1', start_minute: 1020,
      duration_minutes: 30, confirmation_mode: 'before', previous_day_minute: 1140,
      valid_from: 1, valid_until: null, enabled: 1,
    }};
    await assertSucceeds(setDoc(doc(child, schedulePath), schedule));
    const scheduleEditPath = `${entries}/activitySchedules/draft_98765432109876543210`;
    const scheduleEdit = {...edit, kind: 'activitySchedules', payload: {
      edit: edit.payload.edit, enabled: false, effectiveFrom: 1,
    }};
    await assertFails(setDoc(doc(parent, scheduleEditPath), {
      ...scheduleEdit, payload: {...scheduleEdit.payload, enabled: 0},
    }));
    await assertSucceeds(setDoc(doc(parent, scheduleEditPath), scheduleEdit));
    await assertSucceeds(setDoc(doc(child, scheduleEditPath), {...scheduleEdit, id: 1}));
    const occurrencePath = `${entries}/activityOccurrences/1`;
    await assertSucceeds(setDoc(doc(child, occurrencePath), {
      ...activity, kind: 'activityOccurrences', payload: {
        id: 1, schedule_id: null, activity_id: 1, started_at: 1000,
        duration_minutes: 30, action_at: 1000, confirmation_mode: 'before',
        status: 'pending', asked_at: null, target_requested_at: null, activity_log_id: null,
      },
    }));
    const occurrenceEditPath = `${entries}/activityOccurrences/draft_98765432109876543210`;
    const occurrenceEdit = {...edit, kind: 'activityOccurrences', payload: {
      edit: edit.payload.edit, action: 'skipActivity',
    }};
    await assertFails(setDoc(doc(parent, occurrenceEditPath), {
      ...occurrenceEdit, payload: {...occurrenceEdit.payload, action: 'startActivity'},
    }));
    await assertSucceeds(setDoc(doc(parent, occurrenceEditPath), occurrenceEdit));
    await assertSucceeds(setDoc(doc(child, occurrenceEditPath), {...occurrenceEdit, id: 1}));
    const now = Date.now();
    const missedStart = now - 60 * 60 * 1000;
    const missedPath = `${entries}/activityOccurrences/2`;
    const missed = {...activity, kind: 'activityOccurrences', id: '2', payload: {
      id: 2, schedule_id: null, activity_id: 1, started_at: missedStart,
      duration_minutes: 30, action_at: missedStart, confirmation_mode: 'before',
      status: 'pending', asked_at: null, target_requested_at: null, activity_log_id: null,
    }};
    const historyPath = `${entries}/activityOccurrences/draft_12345678901234567890`;
    const history = {...edit, kind: 'activityOccurrences', payload: {
      edit: {id: 2, mirrorId: '2', changeToken: missed.changeToken},
      action: 'recordActivityHistory', startedAt: missedStart, endedAt: now - 60000,
    }};
    await assertSucceeds(setDoc(doc(child, missedPath), missed));
    await assertFails(setDoc(doc(parent, historyPath), history));
    await assertSucceeds(setDoc(doc(child, missedPath), {
      ...missed, payload: {...missed.payload, status: 'missed'},
    }));
    await assertFails(setDoc(doc(outsider, historyPath), {...history, authorUid: 'outsider'}));
    await assertFails(setDoc(doc(parent, historyPath), {
      ...history, payload: {...history.payload, endedAt: now + 600000},
    }));
    await assertSucceeds(setDoc(doc(parent, historyPath), history));
    await assertSucceeds(setDoc(doc(child, historyPath), {...history, id: 2}));
    const mealPath = `${entries}/meals/1`;
    const meal = {...activity, kind: 'meals', payload: {
      id: 1, name: 'Test lunch', category: 'lunch', planned_at: 1000,
      summarized_at: null, consumption_confirmed_ended_at: null, purpose: 'meal',
      status: 'planned', meal_template_id: null, based_on_meal_id: null,
      notes: '', created_at: 1, updated_at: 1,
    }};
    const mealEditPath = `${entries}/meals/draft_98765432109876543210`;
    const mealEdit = {...edit, kind: 'meals', payload: {
      edit: edit.payload.edit, name: 'Renamed lunch', category: 'lunch', notes: '',
      plannedAt: 1000, ingredients: [{ingredientId: 1, grams: 100}],
    }};
    assert.equal((await store.collection(`${entries}/meals`).get()).empty, true);
    await assertSucceeds(setDoc(doc(child, mealPath), {...meal, payload: {...meal.payload, status: 'eating'}}));
    await assertFails(setDoc(doc(parent, mealEditPath), mealEdit));
    await assertSucceeds(setDoc(doc(child, mealPath), meal));
    assert.deepEqual((await assertSucceeds(getDoc(doc(parent, mealPath)))).data(), meal);
    await assertSucceeds(setDoc(doc(parent, mealEditPath), mealEdit));
    await assertSucceeds(setDoc(doc(child, mealEditPath), {...mealEdit, id: 1}));
    await assertFails(getDoc(doc(outsider, path)));
    await assertSucceeds(setDoc(doc(child, path), {...record, payload: {...payload, name: 'Cup'}}));
    await assertFails(deleteDoc(doc(child, path)));
    const deletion = writeBatch(child);
    deletion.set(doc(child, `${family}/typedMirrorDeleteProofs/${sourceId}`), {
      kind: 'portions', recordId: '1', consentRevision: 1,
      publisherEpoch, committedAt: serverTimestamp(),
    });
    deletion.delete(doc(child, path));
    await assertSucceeds(deletion.commit());
    await environment.withSecurityRulesDisabled(async context => {
      assert.equal((await getDoc(doc(context.firestore(), path))).exists(), false);
    });
    await assertSucceeds(setDoc(doc(child, path), record));
    const removedWhileOffPath = `${entries}/portions/2`;
    assert.equal((await assertSucceeds(getDoc(doc(child, removedWhileOffPath)))).exists(), false);
    await assertFails(getDoc(doc(parent, removedWhileOffPath)));
    await assertSucceeds(setDoc(doc(child, removedWhileOffPath), {
      ...record, id: '2', payload: {...payload, id: 2},
    }));
    const draftId = 'draft_12345678901234567890';
    const draftPath = `${entries}/ingredients/${draftId}`;
    const draft = {
      kind: 'ingredients', id: null, authorUid: 'parent', sourceId,
      consentRevision: 1,
      payload: {
        name: 'Cutover ingredient', carbsPer100g: 12, fatPer100g: 3,
        proteinPer100g: 1, fiberPer100g: 2, nutritionConfidence: 1,
      },
    };
    await assertSucceeds(setDoc(doc(parent, draftPath), draft));
    await assertSucceeds(setDoc(doc(child, draftPath), {...draft, id: 7}));
    const ingredient = {
      kind: 'ingredients', id: '7', sourceId, consentRevision: 1,
      publisherEpoch, deleted: false,
      ingredientSearchPrefixes: ['cut', 'cutover', 'ingredient'],
      payload: {
        id: 7, name: 'Cutover ingredient', icon_asset_path: null,
        carbs_per_100g: 12, fat_per_100g: 3, fiber_per_100g: 2,
        protein_per_100g: 1, carbs_label_mode: 'eu', ig: null,
        nutrition_confidence: 1, brand: null, barcode: null,
        is_reference: 0, created_at: 1, updated_at: 1,
      },
    };
    await assertSucceeds(setDoc(doc(child, draftPath), ingredient));
    assert.equal((await assertSucceeds(getDoc(doc(parent, draftPath)))).data().id, '7');
    const ingredients = collection(parent, `${entries}/ingredients`);
    const scope = [where('kind', '==', 'ingredients'), where('sourceId', '==', sourceId),
      where('consentRevision', '==', 1), where('deleted', '==', false)];
    const chatSearch = query(ingredients, ...scope,
      where('ingredientSearchPrefixes', 'array-contains', 'cut'), orderBy(documentId()), limit(40));
    const photoReview = query(ingredients, ...scope, where('payload.id', '==', 7), limit(2));
    assert.deepEqual((await assertSucceeds(getDocs(chatSearch))).docs.map(row => row.id), [draftId]);
    assert.deepEqual((await assertSucceeds(getDocs(photoReview))).docs.map(row => row.id), [draftId]);
    await assertSucceeds(updateDoc(doc(child, control), {enabled: false, consentRevision: 2}));
    await assertFails(getDocs(chatSearch));
    await assertFails(getDocs(photoReview));
    await assertFails(getDoc(doc(parent, path)));
    await assertFails(countPortions(1));
    await assertFails(setDoc(doc(child, path), {...record, payload: {...payload, name: 'Cup'}}));
    const resume = {enabled: true, consentRevision: 3};
    await assertFails(updateDoc(doc(parent, control), resume));
    await assertFails(updateDoc(doc(child, control), {...resume, consentRevision: 2}));
    await assertFails(updateDoc(doc(child, control), {...resume, publisherEpoch: 'c'.repeat(32)}));
    await assertSucceeds(updateDoc(doc(child, control), resume));
    await assertSucceeds(getDoc(doc(child, removedWhileOffPath)));
    await assertFails(getDoc(doc(parent, path)));
    await assertFails(setDoc(doc(child, path), record));
    const pendingDeletion = writeBatch(child);
    pendingDeletion.set(doc(child, `${family}/typedMirrorDeleteProofs/${sourceId}`), {
      kind: 'portions', recordId: '2', consentRevision: 3,
      publisherEpoch, committedAt: serverTimestamp(),
    });
    pendingDeletion.delete(doc(child, removedWhileOffPath));
    await assertSucceeds(pendingDeletion.commit());
    assert.equal((await store.doc(removedWhileOffPath).get()).exists, false);
    const deleteDraft = writeBatch(child);
    deleteDraft.set(doc(child, `${family}/typedMirrorDeleteProofs/${sourceId}`), {
      kind: 'ingredients', recordId: draftId, consentRevision: 3,
      publisherEpoch, committedAt: serverTimestamp(),
    });
    deleteDraft.delete(doc(child, draftPath));
    await assertSucceeds(deleteDraft.commit());
    assert.equal((await store.doc(draftPath).get()).exists, false);
    await assertSucceeds(setDoc(doc(child, path), {...record, consentRevision: 3}));
    await assertSucceeds(getDoc(doc(parent, path)));
    await service.disconnect('parent', {memberId: 'self'});
    await assertFails(getDoc(doc(parent, path)));
    await assertFails(getDoc(doc(parent, source)));
    await assertFails(getDoc(doc(parent, control)));
    await assertSucceeds(updateDoc(doc(child, control), {enabled: false, consentRevision: 4}));
    const nextInvite = await service.createInvite('child', {});
    await service.requestJoin('parent', {inviteId: nextInvite.id, token: nextInvite.token});
    await service.decide('child', {inviteId: nextInvite.id, approve: true, mirrorConsent});
    const preservedGrant = (await store.doc(control).get()).data();
    assert.equal(preservedGrant.consentRevision, 4);
    assert.equal(preservedGrant.enabled, false);
    await assertFails(getDoc(doc(parent, path)));
    await assertSucceeds(updateDoc(doc(child, control), {enabled: true, consentRevision: 5}));
    await assertSucceeds(setDoc(doc(child, path), {...record, consentRevision: 5}));
    await assertSucceeds(getDoc(doc(parent, path)));

    // Equal timestamps at the boundary must still produce distinct pages.
    const scheduledAt = 1796229000000;
    const batch = store.batch();
    for (let id = 1000; id < 1202; id++) {
      batch.set(store.doc(`${entries}/meals/${id}`), {
        ...record, kind: 'meals', id: String(id), consentRevision: 5,
        payload: {id, name: `Plan ${id}`, status: 'planned', purpose: 'meal', planned_at: scheduledAt},
      });
    }
    await batch.commit();
    const dashboard = query(collection(parent, `${entries}/meals`),
      where('kind', '==', 'meals'), where('sourceId', '==', sourceId),
      where('consentRevision', '==', 5), where('deleted', '==', false),
      where('payload.purpose', '==', 'meal'), where('payload.status', '==', 'planned'),
      where('payload.planned_at', '>=', scheduledAt));
    const firstPage = await assertSucceeds(getDocs(query(dashboard, limit(200))));
    const secondPage = await assertSucceeds(getDocs(query(dashboard, startAfter(firstPage.docs.at(-1)), limit(200))));
    assert.equal(firstPage.size, 200);
    assert.deepEqual(secondPage.docs.map(row => row.id), ['1200', '1201']);

    let unsubscribe = () => {};
    let deadline;
    try {
      const movedBoundary = new Promise((resolve, reject) => {
        deadline = setTimeout(() => reject(new Error('Live dashboard boundary did not move')), 10000);
        unsubscribe = onSnapshot(query(dashboard, limit(200)), snapshot => {
          if (!snapshot.metadata.fromCache && snapshot.docs.at(-1)?.id === '1200') {
            resolve(snapshot);
          }
        }, reject);
      });
      await store.doc(`${entries}/meals/1000`).update({'payload.planned_at': scheduledAt + 60_000});
      const newHead = await movedBoundary;
      const newTail = await assertSucceeds(getDocs(query(dashboard, startAfter(newHead.docs.at(-1)), limit(200))));
      assert.deepEqual(newTail.docs.map(row => row.id), ['1201', '1000']);
      assert.equal(new Set([...newHead.docs, ...newTail.docs].map(row => row.id)).size, 202);
    } finally {
      clearTimeout(deadline);
      unsubscribe();
    }

    // The active executor assignment and its entry must advance atomically.
    const assignedPath = `${entries}/portions/2`;
    const assignedRecord = {
      ...record, consentRevision: 5, id: '2', executorAssignment: 1,
      payload: {...payload, id: 2, name: 'Assigned spoon'},
    };
    await assertSucceeds(runTransaction(child, async transaction => {
      await transaction.get(doc(child, 'users/child/family/current'));
      const currentGrant = await transaction.get(doc(child, control));
      assert.equal(currentGrant.data().executorAssignment ?? 0, 0);
      transaction.update(doc(child, control), {executorAssignment: 1});
      transaction.set(doc(child, assignedPath), assignedRecord);
    }));
    assert.equal((await assertSucceeds(getDoc(doc(parent, control)))).data().executorAssignment, 1);
    assert.deepEqual((await assertSucceeds(getDoc(doc(parent, assignedPath)))).data(), assignedRecord);
    const mismatchedAssignmentPath = `${entries}/portions/3`;
    await assertFails(runTransaction(child, async transaction => {
      await transaction.get(doc(child, 'users/child/family/current'));
      const currentGrant = await transaction.get(doc(child, control));
      assert.equal(currentGrant.data().executorAssignment, 1);
      transaction.update(doc(child, control), {executorAssignment: 2});
      transaction.set(doc(child, mismatchedAssignmentPath), {
        ...record, consentRevision: 5, id: '3', executorAssignment: 1,
        payload: {...payload, id: 3, name: 'Wrong assignment'},
      });
    }));
    assert.equal((await store.doc(control).get()).data().executorAssignment, 1);
    assert.equal((await store.doc(mismatchedAssignmentPath).get()).exists, false);
  } finally {
    await environment.cleanup();
    await store.terminate();
    await deleteApp(admin);
  }
});
}
