'use strict';
const testAssert = require('node:assert/strict');
const test=require('node:test');const fs=require('node:fs');
const {initializeTestEnvironment,assertSucceeds,assertFails}=require('@firebase/rules-unit-testing');
const {doc,getDoc,setDoc,deleteDoc,runTransaction,serverTimestamp,getDocs,collection}=require('firebase/firestore');
const {deleteField, Timestamp, updateDoc} = require('firebase/firestore');
const {hash}=require('../../common/security.cjs');
test('meal decision signals and push devices are account-scoped',async()=>{
  const env=await initializeTestEnvironment({projectId:`demo-decision-signals-${process.pid}`,firestore:{rules:fs.readFileSync('firestore.rules','utf8')}});
  try{
    await env.withSecurityRulesDisabled(async context=>{
      const db=context.firestore();
      await setDoc(doc(db,'users/decision-parent/family/current'),{familyId:'decision-family',role:'managingCaregiver'});
      await setDoc(doc(db,'users/child/family/current'),{familyId:'decision-family',role:'child'});
      await setDoc(doc(db,'families/decision-family'),{
        childUid:'child',memberUids:['child','decision-parent'],managerUids:['decision-parent'],
      });
      await setDoc(doc(db,'families/decision-family/members/child'),{role:'child'});
      await setDoc(doc(db,'families/decision-family/members/decision-parent'),{role:'managingCaregiver'});
      await setDoc(doc(db,'familyMealDecisionSignals/decision-parent'),{requestId:'opaque'});
    });
    const claims={email_verified:true,firebase:{sign_in_provider:'google.com'}};
    const own=env.authenticatedContext('decision-parent',claims).firestore();
    const other=env.authenticatedContext('child',claims).firestore();
    const devicePath='familyPushDevices/decision-parent/slots/0';
    const device={
      familyId:'decision-family', epoch:hash(JSON.stringify(['',0])),
      token:'synthetic-fcm-token-0123456789', installationId:'a'.repeat(43),
      counter:1, updatedAt:serverTimestamp(), conversationPush:true, messageReferencePush:true,
    };
    await assertFails(setDoc(doc(other,devicePath),device));
    await assertFails(setDoc(doc(own,'familyPushDevices/decision-parent/slots/10'),device));
    await assertFails(setDoc(doc(own,devicePath),{...device,epoch:'0'.repeat(64)}));
    await assertSucceeds(setDoc(doc(own,devicePath),device));
    await assertFails(getDoc(doc(other,devicePath)));
    const childDevicePath = 'familyPushDevices/child/slots/0';
    const childDevice = {...device, installationId: 'c'.repeat(43),
      token: 'synthetic-child-fcm-token-0123456789'};
    await assertSucceeds(setDoc(doc(other, childDevicePath), childDevice));
    await assertFails(getDoc(doc(own, childDevicePath)));
    await assertFails(deleteDoc(doc(own, childDevicePath)));
    await assertSucceeds(deleteDoc(doc(other, childDevicePath)));
    await assertFails(setDoc(doc(own,devicePath),device));
    await assertSucceeds(setDoc(doc(own,devicePath),{...device,counter:2}));
    const sharedSlot = {...device, counter:3, chatPush:true, decisionPush:true,
      chatCounter:2, decisionCounter:3, tokenCounter:3};
    await assertSucceeds(setDoc(doc(own,devicePath),sharedSlot));
    await assertSucceeds(setDoc(doc(own,devicePath),{
      ...sharedSlot, counter:4, chatPush:false, chatCounter:4,
      conversationPush:false, messageReferencePush:false,
    }));
    const afterChatDisabled = (await getDoc(doc(own,devicePath))).data();
    testAssert.equal(afterChatDisabled.decisionPush, true);
    testAssert.equal(afterChatDisabled.token, device.token);
    await assertFails(setDoc(doc(own,devicePath),sharedSlot));
    await assertSucceeds(setDoc(doc(own,devicePath),{
      ...afterChatDisabled, counter:5, decisionPush:false,
      decisionCounter:5, updatedAt:serverTimestamp(),
    }));
    await assertSucceeds(deleteDoc(doc(own,devicePath)));
    await assertSucceeds(runTransaction(own, async tx => {
      const slots = [];
      for (let slot = 0; slot < 10; slot++) {
        slots.push(await tx.get(doc(own, `familyPushDevices/decision-parent/slots/${slot}`)));
      }
      tx.set(slots.find(slot => !slot.exists()).ref, device);
    }));
    const otherSlot = doc(own,'familyPushDevices/decision-parent/slots/1');
    await assertSucceeds(setDoc(otherSlot, {...device, installationId:'b'.repeat(43)}));
    await assertFails(deleteDoc(doc(other,devicePath)));
    await assertSucceeds(runTransaction(own, async tx => {
      const slots = [];
      for (let slot = 0; slot < 10; slot++) {
        slots.push(await tx.get(doc(own, `familyPushDevices/decision-parent/slots/${slot}`)));
      }
      for (const slot of slots.filter(slot => slot.data()?.installationId === device.installationId)) {
        tx.delete(slot.ref);
      }
    }));
    if (!(await getDoc(otherSlot)).exists() || (await getDoc(doc(own,devicePath))).exists()) {
      throw Error('Revocation affected the wrong installation');
    }
    await env.withSecurityRulesDisabled(async context => {
      await setDoc(doc(context.firestore(), devicePath), {
        ...device, epoch: '0'.repeat(64), counter: 50,
      });
    });
    await assertSucceeds(setDoc(doc(own, devicePath), {
      ...device, installationId: 'd'.repeat(43),
    }));
    testAssert.equal((await getDoc(doc(own, devicePath))).data().epoch, device.epoch);
    await assertSucceeds(getDoc(doc(own,'familyMealDecisionSignals/decision-parent')));
    await assertFails(getDoc(doc(own,'familyMealDecisionSignals/other-parent')));
    await assertFails(getDocs(collection(own,'familyMealDecisionSignals')));
    await assertFails(setDoc(doc(own,'familyMealDecisionSignals/decision-parent'),{requestId:'forged'}));
    const preferences = doc(own,'familyMealDecisionPreferences/decision-parent');
    await assertSucceeds(getDoc(preferences));
    await assertFails(setDoc(preferences,{forged:true}));
    for (const path of ['familyMealDecisionNotifications/job','familyMealDecisionDispatches/job','familyMealDecisionDeviceBindings/token']) {
      await assertFails(getDoc(doc(own,path)));await assertFails(setDoc(doc(own,path),{forged:true}));
    }
    await assertFails(getDoc(doc(env.unauthenticatedContext().firestore(),'familyMealDecisionSignals/decision-parent')));
    await assertFails(getDoc(doc(env.authenticatedContext('decision-parent',{email_verified:true,firebase:{sign_in_provider:'password'}}).firestore(),'familyMealDecisionSignals/decision-parent')));
    await assertFails(getDoc(doc(env.authenticatedContext('decision-stranger',claims).firestore(),'familyMealDecisionSignals/decision-stranger')));
  }finally{await env.cleanup();}
});

test('only the assigned caregiver can publish current meal decision presence', async () => {
  const env = await initializeTestEnvironment({
    projectId: `demo-decision-presence-${process.pid}`,
    firestore: {rules: fs.readFileSync('firestore.rules', 'utf8')},
  });
  const familyId = 'presence-family';
  const path = `families/${familyId}/requests/test-meal-presence`;
  const epoch = hash(JSON.stringify(['', 0]));
  const participants = {child: 'child', parent: 'managingCaregiver', other: 'managingCaregiver'};
  const claims = {email_verified: true, firebase: {sign_in_provider: 'google.com'}};
  const request = uid => doc(env.authenticatedContext(uid, claims).firestore(), path);
  const presence = (uid, stage = 'context', present = true) => ({
    uid, stage, present, updatedAt: serverTimestamp(),
  });
  try {
    await env.withSecurityRulesDisabled(async context => {
      const db = context.firestore();
      await setDoc(doc(db, `families/${familyId}`), {
        childUid: 'child', memberUids: Object.keys(participants), managerUids: ['parent', 'other'],
      });
      for (const [uid, role] of Object.entries(participants)) {
        await setDoc(doc(db, `users/${uid}/family/current`), {familyId, role});
        await setDoc(doc(db, `families/${familyId}/members/${uid}`), {role});
        if (role === 'managingCaregiver') {
          await setDoc(doc(db, `familyMealDecisionPreferences/${uid}`), {enabled: true});
        }
      }
      await setDoc(doc(db, path), {
        type: 'mealDecision', status: 'pending', details: {},
        senderUid: 'child', senderEpoch: epoch, recipientUid: 'parent', recipientEpoch: epoch,
        eligibleCaregiverKeys: [`parent:${epoch}`, `other:${epoch}`],
        expiresAt: Timestamp.fromMillis(Date.now() + 120000),
      });
    });

    const parent = request('parent');
    const child = request('child');
    const other = request('other');
    await assertFails(updateDoc(parent, {decisionPresence: presence('parent')}));
    await assertSucceeds(updateDoc(parent, {claimedByUid: 'parent', claimedByEpoch: epoch}));
    await assertFails(updateDoc(child, {decisionPresence: presence('parent')}));
    await assertFails(updateDoc(other, {decisionPresence: presence('parent')}));
    await assertFails(updateDoc(parent, {decisionPresence: presence('other')}));
    await assertFails(updateDoc(parent, {decisionPresence: presence('parent', 'invalid')}));
    await assertFails(updateDoc(parent, {
      decisionPresence: {...presence('parent'), updatedAt: Timestamp.fromMillis(Date.now() + 300000)},
    }));
    await assertFails(updateDoc(parent, {decisionPresence: presence('parent'), details: {changed: true}}));
    await assertSucceeds(updateDoc(parent, {decisionPresence: presence('parent', 'decision')}));
    const published = (await assertSucceeds(getDoc(child))).data().decisionPresence;
    testAssert.equal(published.stage, 'decision');
    testAssert.equal(published.present, true);
    testAssert.ok(published.updatedAt instanceof Timestamp);
    await assertSucceeds(updateDoc(parent, {decisionPresence: presence('parent', 'decision', false)}));
    testAssert.equal((await getDoc(child)).data().decisionPresence.present, false);

    await assertSucceeds(updateDoc(parent, {
      claimedByUid: 'other', claimedByEpoch: epoch, handoverFromUid: 'parent',
      decisionPresence: deleteField(),
    }));
    testAssert.equal((await getDoc(child)).data().decisionPresence, undefined);
    await assertFails(updateDoc(parent, {decisionPresence: presence('parent')}));
    await assertSucceeds(updateDoc(other, {decisionPresence: presence('other')}));
    testAssert.equal((await getDoc(child)).data().decisionPresence.uid, 'other');
  } finally {
    await env.cleanup();
  }
});
