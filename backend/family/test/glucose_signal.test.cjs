'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const {MemoryStore} = require('./memory_store.cjs');
const {hash} = require('../common/security.cjs');
const {createGlucoseSignalDispatcher} = require('../common/glucose_signal.cjs');

function fixture() {
  const store = new MemoryStore();
  const now = 1000000;
  const epoch = hash(JSON.stringify(['invite', 1]));
  const rows = {
    'families/family': {childUid: 'child', managerUids: ['caregiver', 'removed'], memberUids: ['child', 'caregiver']},
    'users/child/family/current': {role: 'child', familyId: 'family'},
    'families/family/members/child': {role: 'child'},
    'users/caregiver/family/current': {role: 'managingCaregiver', familyId: 'family'},
    'families/family/members/caregiver': {role: 'managingCaregiver', invitationId: 'invite', joinedAt: 1},
    'families/family/glucoseSignal/current': {at: now},
    'families/family/glucoseConsent/current': {enabled: true, updatedAt: now - 1, epoch: hash(JSON.stringify(['', 0]))},
    'familyPushDevices/caregiver/slots/0': {familyId: 'family', epoch, token: 'valid', glucosePush: true},
    'familyPushDevices/caregiver/slots/1': {familyId: 'family', epoch, token: 'disabled', glucosePush: false},
    'familyPushDevices/caregiver/slots/2': {familyId: 'family', epoch: 'old', token: 'old', glucosePush: true},
    'familyPushDevices/caregiver/slots/3': {familyId: 'family', epoch, token: 'valid', glucosePush: true},
    'familyPushDevices/removed/slots/0': {familyId: 'family', epoch, token: 'removed', glucosePush: true},
  };
  for (const [key, value] of Object.entries(rows)) store.values.set(key, value);
  const sent = [];
  const dispatch = createGlucoseSignalDispatcher({store, now: () => now,
    messaging: {sendEachForMulticast: async message => sent.push(message)}});
  return {store, now, sent, dispatch};
}
test('only current opted-in caregiver gets an opaque invalidation', async () => {
  const {now, sent, dispatch} = fixture();
  await dispatch('family', now);
  assert.deepEqual(sent, [{
    tokens: ['valid'], data: {type: 'glucose_available'},
    android: {priority: 'normal', ttl: 240000, collapseKey: 'glucose_available'},
  }]);
});
test('revoked membership and outdated signal cannot dispatch', async () => {
  const {store, now, sent, dispatch} = fixture();
  await dispatch('family', now - 1);
  store.values.delete('users/caregiver/family/current');
  await dispatch('family', now);
  assert.deepEqual(sent, []);
});
test('no delivery when child membership is gone', async () => {
  const {store, now, sent, dispatch} = fixture();
  store.values.delete('users/child/family/current');
  await dispatch('family', now);
  assert.deepEqual(sent, []);
});

test('disabled or renewed consent blocks queued signal, duplicates dispatched once', async () => {
  const {store, now, sent, dispatch} = fixture();
  store.values.set('families/family/glucoseConsent/current', {enabled: false, updatedAt: now});
  await dispatch('family', now);
  assert.equal(sent.length, 0);
  store.values.set('families/family/glucoseConsent/current', {enabled: true, updatedAt: now - 1, epoch: hash(JSON.stringify(['', 0]))});
  await dispatch('family', now);
  await dispatch('family', now);
  assert.equal(sent.length, 1);
});

test('small server clock skew still delivers and TTL never exceeds budget', async () => {
  const {store, now, sent, dispatch} = fixture();
  store.values.set('families/family/glucoseSignal/current', {at: now + 15000});
  await dispatch('family', now + 15000);
  assert.equal(sent.length, 1);
  assert.equal(sent[0].android.ttl, 240000);
});

test('WidgetKit path is optional, exact, deduplicated and isolated from FCM', async () => {
  const {store,now}=fixture();
  const consent=store.values.get('families/family/glucoseConsent/current');
  consent.revision=1;
  const widget={familyId:'family',epoch:hash(JSON.stringify(['invite',1])),childEpoch:consent.epoch,
    consentRevision:1,environment:'sandbox',token:'ab'.repeat(32),kind:'iphone',counter:1,
    digest:'1'.repeat(64),authTime:now-1000,issuedAt:now-1,expiresAt:now+60_000};
  store.values.set('appleGlucoseWidgets/caregiver/slots/first',widget);
  store.values.set('appleGlucoseWidgets/caregiver/slots/another',{...widget,digest:'2'.repeat(64)});
  store.values.set('appleGlucoseWidgets/caregiver/slots/retired',{counter:5});
  store.values.set('appleGlucoseWidgets/caregiver/slots/prod',{...widget,environment:'production'});
  const apple=[];
  const dispatcher=createGlucoseSignalDispatcher({store,now:()=>now,
    messaging:{sendEachForMulticast:async()=>{throw Error('FCM failure');}},
    widgetEnvironment:'sandbox',widgetAccountAllowed:async()=>true,
    widgetSender:async data=>{apple.push(data);return {status:'accepted'};}});
  await assert.rejects(dispatcher('family',now),/Glucose signal delivery failed/);
  assert.deepEqual(apple,[{kind:'iphone',token:widget.token,signalAt:now}]);
});

test('revocation during account verification blocks Apple send', async () => {
  const {store,now}=fixture();
  const consent=store.values.get('families/family/glucoseConsent/current');
  consent.revision=1;
  store.values.set('appleGlucoseWidgets/caregiver/slots/first',{
    familyId:'family',epoch:hash(JSON.stringify(['invite',1])),childEpoch:consent.epoch,
    consentRevision:1,environment:'sandbox',token:'ab'.repeat(32),kind:'iphone',counter:1,
    digest:'1'.repeat(64),authTime:now-1000,issuedAt:now-1,expiresAt:now+60_000});
  const apple=[];
  const dispatcher=createGlucoseSignalDispatcher({store,now:()=>now,
    messaging:{sendEachForMulticast:async()=>{}},
    widgetEnvironment:'sandbox',widgetAccountAllowed:async()=>{
      store.values.get('families/family/glucoseConsent/current').enabled=false; return true;
    },widgetSender:async data=>{apple.push(data);return {status:'accepted'};}});
  await dispatcher('family',now);
  assert.equal(apple.length,0);
});

test('late APNs unregistered response cannot erase a rotated token', async () => {
  const {store,now}=fixture();
  const consent=store.values.get('families/family/glucoseConsent/current');
  consent.revision=1;
  const path='appleGlucoseWidgets/caregiver/slots/first';
  const widget={familyId:'family',epoch:hash(JSON.stringify(['invite',1])),childEpoch:consent.epoch,
    consentRevision:1,environment:'sandbox',token:'ab'.repeat(32),kind:'iphone',counter:1,
    digest:'1'.repeat(64),authTime:now-1000,issuedAt:now-1,expiresAt:now+60_000};
  store.values.set(path,widget);
  store.values.set('appleGlucoseWidgetGrants/'+widget.digest,{uid:'caregiver'});
  const sender=createGlucoseSignalDispatcher({store,now:()=>now,
    messaging:{sendEachForMulticast:async()=>{}},widgetEnvironment:'sandbox',
    widgetAccountAllowed:async()=>true,widgetSender:async()=>{
      store.values.set(path,{...widget,counter:2,token:'cd'.repeat(32),digest:'2'.repeat(64)});
      return {status:'unregistered'};
    }});
  await sender('family',now);
  assert.equal(store.values.get(path).counter,2);
  assert.equal(store.values.get(path).token,'cd'.repeat(32));
});

test('silent iPhone fallback is independently throttled and expires without disrupting Android', async()=>{
  const {store,now}=fixture();
  const base=store.values.get('familyPushDevices/caregiver/slots/0');
  assert.ok(base);
  store.values.set('familyPushDevices/caregiver/slots/6',{...base,token:'apple',glucoseAppleFallbackUntil:now+50*60_000});
  store.values.set('familyPushDevices/caregiver/slots/7',{...base,token:'expired',glucoseAppleFallbackUntil:now-1});
  let clock=now;
  const sent=[];
  const dispatch=createGlucoseSignalDispatcher({store,now:()=>clock,appleFallbackEnabled:()=>true,messaging:{sendEachForMulticast:async message=>sent.push(message)}});
  const signal=async(offset)=>{
    clock=now+offset;store.values.set('families/family/glucoseSignal/current',{at:clock});
    await dispatch('family',clock);
  };
  await signal(0);
  assert.deepEqual(sent[0].tokens,['valid']);
  assert.deepEqual(sent[1],{
    tokens:['apple'],data:{type:'glucose_available'},
    apns:{headers:{'apns-push-type':'background','apns-priority':'5','apns-collapse-id':'glucose_available',
      'apns-expiration':String(Math.floor((now+240000)/1000))},payload:{aps:{contentAvailable:true}}},
  });
  // Verify the pinned Firebase Admin SDK's actual wire transformation,
  // without connecting to production or sending a notification. The internal
  // validator is inspected here only in this integration regression test.
  const path=require('node:path');
  const {validateMessage}=require(path.join(path.dirname(require.resolve('firebase-admin/messaging')),
    'messaging-internal.js'));
  const {tokens,...message}=structuredClone(sent[1]);
  const wire={...message,token:tokens[0]};
  validateMessage(wire);
  assert.deepEqual(wire.apns.payload,{aps:{'content-available':1}});
  assert.deepEqual(wire.data,{type:'glucose_available'});
  assert.equal(wire.notification,undefined);
  const {tokens:androidTokens,...androidMessage}=structuredClone(sent[0]);
  const androidWire={...androidMessage,token:androidTokens[0]};
  validateMessage(androidWire);
  assert.equal(androidWire.apns,undefined);
  assert.equal(androidWire.notification,undefined);
  await signal(5*60_000);
  assert.deepEqual(sent[2].tokens,['valid']);
  await signal(20*60_000);
  assert.deepEqual(sent[3].tokens,['valid']);
  assert.deepEqual(sent[4].tokens,['apple']);
  await signal(50*60_000);
  assert.equal(sent.length,6);
  assert.deepEqual(sent[5].tokens,['valid']);
});


test('disabled iOS fallback does not enqueue an Android variant for the same token', async()=>{
  const {store,now,dispatch,sent}=fixture();
  const base=store.values.get('familyPushDevices/caregiver/slots/0');
  store.values.set('familyPushDevices/caregiver/slots/6',{...base,token:'valid',glucoseAppleFallbackUntil:now+60000});
  await dispatch('family',now);
  assert.deepEqual(sent,[]);
});
