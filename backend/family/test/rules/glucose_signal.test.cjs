'use strict';
const test = require('node:test');
const fs = require('node:fs');
const {initializeTestEnvironment, assertSucceeds, assertFails} = require('@firebase/rules-unit-testing');
const {doc, setDoc, getDoc, serverTimestamp, Timestamp} = require('firebase/firestore');
const {hash} = require('../../common/security.cjs');

test('glucose signal is child-consented, rate-limited, and content-free', async () => {
  const env = await initializeTestEnvironment({projectId: `demo-glucose-${process.pid}`, firestore: {
    rules: fs.readFileSync('firestore.rules', 'utf8'),
  }});
  try {
    await env.withSecurityRulesDisabled(async context => {
      const db = context.firestore();
      const rows = {
        'families/family': {childUid: 'child', memberUids: ['child', 'parent'], managerUids: ['parent']},
        'users/child/family/current': {familyId: 'family', role: 'child'},
        'users/parent/family/current': {familyId: 'family', role: 'managingCaregiver'},
        'families/family/members/child': {role: 'child'},
        'families/family/members/parent': {role: 'managingCaregiver'},
      };
      for (const [path, value] of Object.entries(rows)) await setDoc(doc(db, path), value);
    });
    const claims = {email_verified: true, firebase: {sign_in_provider: 'google.com'}};
    const child = env.authenticatedContext('child', claims).firestore();
    const parent = env.authenticatedContext('parent', claims).firestore();
    const stranger = env.authenticatedContext('stranger', claims).firestore();
    const consent = 'families/family/glucoseConsent/current';
    const signal = 'families/family/glucoseSignal/current';
    const epoch = hash(JSON.stringify(['', 0]));
    const change = (enabled, revision) => ({enabled, revision, epoch, updatedAt: serverTimestamp()});
    const poke = () => ({at: serverTimestamp()});
    await assertSucceeds(getDoc(doc(parent, consent)));
    await assertFails(setDoc(doc(child, signal), poke()));
    await assertFails(setDoc(doc(parent, consent), change(true, 1)));
    await assertFails(setDoc(doc(child, consent), {...change(true, 1), mgDl: 126}));
    await assertSucceeds(setDoc(doc(child, consent), change(true, 1)));
    await assertSucceeds(getDoc(doc(parent, consent)));
    await assertFails(getDoc(doc(stranger, consent)));
    // Ordinary opt-in and opt-out preserve the unrelated decision channel.
    const slot = doc(parent, 'familyPushDevices/parent/slots/0');
    const registration = {
      familyId: 'family', epoch, installationId: 'x'.repeat(43),
      token: 'synthetic-device-token-for-test-only', counter: 1,
      chatCounter: 0, decisionCounter: 1, glucoseCounter: 1,
      tokenCounter: 1, updatedAt: serverTimestamp(), chatPush: false,
      conversationPush: false, messageReferencePush: false,
      decisionPush: true, glucosePush: true,
    };
    await assertSucceeds(setDoc(slot, registration));
    await assertSucceeds(setDoc(slot, {
      ...registration, counter: 2, glucoseCounter: 2, glucosePush: false,
      updatedAt: serverTimestamp(),
    }));
    const disabledSlot = (await assertSucceeds(getDoc(slot))).data();
    if (disabledSlot.decisionPush !== true || disabledSlot.glucosePush !== false) {
      throw new Error('Opt-out did not preserve the decision channel');
    }
    // Silent iPhone fallback is an intentional, time-bounded registration.
    const appleSlot = doc(parent, 'familyPushDevices/parent/slots/1');
    const apple = {...registration, installationId: 'y'.repeat(43),
      glucoseAppleFallbackUntil: Date.now() + 7 * 3600000};
    await assertFails(setDoc(appleSlot, {...apple, glucoseAppleFallbackUntil: Date.now() + 9 * 3600000}));
    await assertFails(setDoc(appleSlot, {...apple, glucoseAppleFallbackUntil: 'forever'}));
    await assertFails(setDoc(appleSlot, {...apple, glucosePush: false}));
    await assertSucceeds(setDoc(appleSlot, apple));
    await assertSucceeds(setDoc(appleSlot, {...apple, counter:2, glucoseCounter:2,
      glucoseAppleFallbackUntil: Date.now() + 6 * 3600000, updatedAt:serverTimestamp()}));
    const withoutLease = {...apple, counter:3, glucoseCounter:3, glucosePush:false,
      updatedAt:serverTimestamp()};
    delete withoutLease.glucoseAppleFallbackUntil;
    await assertSucceeds(setDoc(appleSlot, withoutLease));
    await assertFails(setDoc(doc(parent, signal), poke()));
    await assertFails(setDoc(doc(child, signal), {...poke(), mgDl: 126}));
    await assertSucceeds(setDoc(doc(child, signal), poke()));
    await assertFails(getDoc(doc(parent, signal)));
    await assertFails(setDoc(doc(child, signal), poke()));
    await env.withSecurityRulesDisabled(async ctx => {
      await setDoc(doc(ctx.firestore(), signal), {at: Timestamp.fromMillis(Date.now() - 300000)});
    });
    await assertSucceeds(setDoc(doc(child, signal), poke()));
    await assertSucceeds(setDoc(doc(child, consent), change(false, 2)));
    await assertFails(setDoc(doc(child, consent), change(true, 1)));
    await env.withSecurityRulesDisabled(async ctx => {
      await setDoc(doc(ctx.firestore(), signal), {at: Timestamp.fromMillis(Date.now() - 300000)});
    });
    await assertFails(setDoc(doc(child, signal), poke()));
    await assertSucceeds(setDoc(doc(child, consent), change(true, 3)));
    await env.withSecurityRulesDisabled(async ctx => {
      await setDoc(doc(ctx.firestore(), 'families/family/members/child'), {
        role: 'child', invitationId: 'new', joinedAt: 123,
      });
    });
    await assertFails(getDoc(doc(parent, consent)));
    await assertSucceeds(getDoc(doc(child, consent)));
    await assertFails(setDoc(doc(child, signal), poke()));
  } finally {
    await env.cleanup();
  }
});
