'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const {MemoryStore} = require('./memory_store.cjs');
const {createDecisionNotifications} = require('../common/decision_notifications.cjs');
const {requestPath, epoch, decisionRequest, useFirestoreTimestamps} = require('./support/decision_request_fixture.cjs');

function fixture() {
  const store = new MemoryStore(), messages = [];
  useFirestoreTimestamps(store);
  const put = (path,value) => store.values.set(path,value);
  put('families/family/mirror/source',{sourceId:'current'});
  put(requestPath,decisionRequest({status:'rejected'}));
  put('families/family',{childUid:'child',memberUids:['child','carer'],managerUids:['carer']});
  put('users/child/family/current',{familyId:'family',role:'child'});
  put('families/family/members/child',{role:'child'});
  put('familyPushDevices/child/slots/0',{familyId:'family',epoch,decisionPush:true,token:'child-token'});
  const service = createDecisionNotifications({store,now:()=>1000,messaging:{sendEachForMulticast:async message => { messages.push(message); return {responses:[{success:true}]}; }}});
  return {store,messages,service,job:{familyId:'family',childUid:'child',recipientUid:'child',requestId:'request',kind:'response'}};
}

test('all-declined child notification is delivered once with bounded TTL', async () => {
  const {service,messages,job} = fixture();
  await service.dispatch('job',job);
  await service.dispatch('job',job);
  assert.equal(messages.length,1);
  assert.deepEqual(messages[0].data,{requestId:'request'});
  assert.equal(messages[0].android.ttl,2000);
});

test('terminal notification still requires current source, membership, deadline and terminal status', async () => {
  for (const [path,value] of [
    ['families/family/mirror/source',{sourceId:'replaced'}],
    ['families/family',{childUid:'child',memberUids:['carer'],managerUids:['carer']}],
    ['users/child/family/current',{familyId:'other',role:'child'}],
    ['families/family/members/child',{role:'managingCaregiver'}],
    [requestPath,decisionRequest({status:'rejected',deadline:1000})],
    [requestPath,decisionRequest()],
  ]) {
    const {store,service,messages,job} = fixture();
    store.values.set(path,value);
    await service.dispatch('job',job);
    assert.equal(messages.length,0,path);
  }
});

test('expired all-declined requests cannot notify a caregiver as an open request', async () => {
  const {store,service,messages} = fixture();
  store.values.set('users/carer/family/current',{familyId:'family',role:'managingCaregiver'});
  store.values.set('families/family/members/carer',{role:'managingCaregiver'});
  store.values.set('familyPushDevices/carer/slots/0',{familyId:'family',epoch,decisionPush:true,token:'carer-token'});
  await service.dispatch('job',{familyId:'family',childUid:'child',recipientUid:'carer',requestId:'request',kind:'request'});
  assert.equal(messages.length,0);
});
