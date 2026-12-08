'use strict';
const test=require('node:test');
const assert=require('node:assert/strict');
const {createAppleWidgetEndpoints,bounded}=require('../common/apple_widget_endpoints.cjs');
const grant='a'.repeat(43);
function fixture(enabled=true) {
  const calls=[];
  const profile={emailVerified:true,disabled:false,tokensValidAfterTime:new Date(0).toISOString(),providerData:[{providerId:'google.com',email:'synthetic@example.invalid'}]};
  const auth={verifyIdToken:async(token,revoke)=>{assert.equal(revoke,true);return {uid:'caregiver',auth_time:1_800_000_000};},getUser:async()=>profile};
  const service={issueTicket:async(uid,data)=>{calls.push(['issue',uid]);return 'synthetic-ticket';},
    register:async(uid,data,ticket)=>{calls.push(['register',uid]);return {grant};},
    revoke:async uid=>{calls.push(['revoke',uid]);return true;},
    check:async(value,{accountAllowed})=>{calls.push(['check']);return value===grant&&await accountAllowed('caregiver',1_800_000_000_000);}};
  const endpoints=createAppleWidgetEndpoints({service,auth,enabled:()=>enabled});
  const request={auth:{uid:'caregiver',token:{firebase:{sign_in_provider:'google.com'},email_verified:true}},app:{},
    rawRequest:{headers:{authorization:'Bearer synthetic'}}, data:{}};
  function response(){const headers={},r={headers,statusCode:0,body:null,set(k,v){headers[k]=v;},status(v){r.statusCode=v;return r;},json(v){r.body=v;return r;}};return r;}
  return {calls,endpoints,request,response};
}
test('foreground endpoints require auth and App Check and exact registration shape',async()=>{
  const {calls,endpoints,request}=fixture();
  await assert.rejects(endpoints.issue({...request,app:null}),e=>e.code==='failed-precondition');
  assert.deepEqual(await endpoints.issue(request),{ticket:'synthetic-ticket'});
  await assert.rejects(endpoints.register({...request,data:{registration:{},ticket:'synthetic',glucose:100}}),e=>e.code==='invalid-argument');
  assert.deepEqual(await endpoints.register({...request,data:{registration:{},ticket:'synthetic'}}),{grant});
  assert.deepEqual(calls,[['issue','caregiver'],['register','caregiver']]);
});
test('admission is POST-only, exact bearer, no cache or identity in response',async()=>{
  const {endpoints,response,calls}=fixture();
  const req={method:'POST',headers:{authorization:'Bearer '+grant},query:{}};
  const valid=response();await endpoints.check(req,valid);assert.equal(valid.statusCode,200);assert.deepEqual(valid.body,{allowed:true});
  assert.equal(valid.headers['Cache-Control'],'no-store, max-age=0');
  for(const patch of [{method:'GET'},{query:{grant}},{headers:{authorization:'Bearer wrong'}},{rawBody:Buffer.from('data')}]){
    const invalid=response();await endpoints.check({...req,...patch},invalid);assert.equal(invalid.statusCode,403);assert.deepEqual(invalid.body,{allowed:false});
  }
  assert.deepEqual(calls,[['check']]);
  const disabled=fixture(false), res=disabled.response();await disabled.endpoints.check(req,res);assert.equal(res.statusCode,403);
});
test('account verifier timeout is bounded',async()=>{await assert.rejects(bounded(()=>new Promise(()=>{}),5),/Operation timeout/);});

test('temporary admission failures do not masquerade as confirmed revocation',async()=>{
  const {response}=fixture();
  const {FamilyError}=require('../common/security.cjs');
  for (const [error,status] of [[new FamilyError('resource-exhausted'),429],[new Error('Auth unavailable'),503]]) {
    const endpoints=createAppleWidgetEndpoints({service:{check:async()=>{throw error;}},auth:{},enabled:()=>true});
    const res=response();
    await endpoints.check({method:'POST',headers:{authorization:'Bearer '+grant},query:{}},res);
    assert.equal(res.statusCode,status);
    assert.deepEqual(res.body,{allowed:false});
  }
});
