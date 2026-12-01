'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const {MemoryStore} = require('./memory_store.cjs');
const {createDecisionNotifications} = require('../common/decision_notifications.cjs');
const {requestPath, epoch, decisionRequest, useFirestoreTimestamps} = require('./support/decision_request_fixture.cjs');

function fixture() {
  const store = new MemoryStore();
  useFirestoreTimestamps(store);
  const messages = [];
  let time = 1000;
  const service = createDecisionNotifications({store, now: () => time, messaging: {sendEachForMulticast: async message => messages.push(message)}});
  const put = (path, value) => store.values.set(path, value);
  put(requestPath, decisionRequest());
  put('families/family', {childUid:'child', memberUids:['child','carer'], managerUids:['carer']});
  put('users/carer/family/current', {familyId:'family', role:'managingCaregiver'});
  put('families/family/members/carer', {role:'managingCaregiver'});
  put('familyPushDevices/carer/slots/0', {familyId: 'family', epoch, decisionPush: true, token: 'device-token'});
  return {store, service, messages, setTime: value => {time = value;}, job: {familyId:'family', childUid:'child', recipientUid:'carer', requestId:'request'}};
}

test('sends only opaque ID, bounds TTL, and ignores duplicate jobs', async () => {
  const {service,messages,job} = fixture();
  await service.dispatch('job',job);
  await service.dispatch('job',job);
  assert.equal(messages.length,1);
  assert.deepEqual(messages[0].data,{requestId:'request'});
  assert.deepEqual(messages[0].android,{priority:'high',ttl:2000});
});

test('rechecks current membership, opt-in, deadline and request state', async () => {
  for (const [path, value] of [
    ['familyPushDevices/carer/slots/0',{familyId:'family', epoch, decisionPush:false, token:'device-token'}],
    ['users/carer/family/current',{familyId:'other',role:'managingCaregiver'}],
    ['families/family/members/carer',{role:'child'}],
    ['families/family',{childUid:'child', memberUids:['child'], managerUids:[]}],
    [requestPath,decisionRequest({deadline:1000})],
    [requestPath,decisionRequest({status:'answered'})],
    [requestPath,decisionRequest({eligibleCaregiverKeys:[]})],
  ]) {
    const {store,service,messages,job} = fixture();
    store.values.set(path,value);
    await service.dispatch('job',job);
    assert.equal(messages.length,0,path);
  }
});

test('dispatch uses only opted-in SDK slots in the current membership epoch', async () => {
  const {store, service, messages, job} = fixture();
  const slot = {familyId: 'family', epoch, decisionPush: true, installationId: 'a'.repeat(43), counter: 1};
  store.values.set('familyPushDevices/carer/slots/0', {...slot, token: 'device-token'});
  store.values.set('familyPushDevices/carer/slots/1', {...slot, token: 'sdk-device-token'});
  store.values.set('familyPushDevices/carer/slots/2', {...slot, token: 'stale-device', epoch: 'old'});
  store.values.set('familyPushDevices/carer/slots/3', {...slot, token: 'chat-only', decisionPush: false});
  await service.dispatch('sdkJob', {...job, familyId: 'family'});
  assert.equal(messages.length, 1);
  assert.deepEqual(messages[0].tokens.sort(), ['device-token', 'sdk-device-token']);
  store.values.set('familyPushDevices/carer/slots/0', {...slot, token: 'device-token', decisionPush: false});
  await service.dispatch('sdkOptOutJob', {...job, familyId: 'family'});
  assert.deepEqual(messages[1].tokens, ['sdk-device-token']);
  store.values.set('familyMealDecisionPreferences/carer', {enabled:true});
  store.values.set('familyMealDecisionPreferences/carer/devices/a', {token:'retired-device'});
  await service.dispatch('sdkOnlyJob', {...job, familyId: 'family'});
  assert.deepEqual(messages[2].tokens, ['sdk-device-token']);
});

test('child response reaches an SDK-only device and requires current membership and mirror source', async () => {
  const {store,service,messages} = fixture();
  store.values.set('families/family/mirror/source', {sourceId:'current'});
  store.values.set(requestPath, decisionRequest({status:'answered'}));
  store.values.set('users/child/family/current', {familyId:'family',role:'child'});
  store.values.set('families/family/members/child', {role:'child'});
  store.values.set('familyPushDevices/child/slots/0', {
    familyId: 'family', epoch, decisionPush: true,
    installationId: 'a'.repeat(43), counter: 1, token: 'child-token',
  });
  const job = {familyId:'family',childUid:'child',recipientUid:'child',requestId:'request',kind:'response'};
  await service.dispatch('childJob',job);
  assert.equal(messages.length,1);
  assert.deepEqual(messages[0].tokens, ['child-token']);
  assert.deepEqual(messages[0].data, {requestId: 'request'});
  store.values.set('families/family/mirror/source', {sourceId:'replaced'});
  await service.dispatch('otherJob',job);
  assert.equal(messages.length,1);
});

test('a dispatch delayed until the deadline does not send a stale push', async () => {
  const {store, service, messages, job, setTime} = fixture();
  const runTransaction = store.runTransaction.bind(store);
  store.runTransaction = async callback => {
    const result = await runTransaction(callback);
    setTime(3000);
    return result;
  };
  await service.dispatch('job', job);
  assert.equal(messages.length, 0);
});
