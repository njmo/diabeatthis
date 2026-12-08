'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const {MemoryStore} = require('./memory_store.cjs');
const {hash} = require('../common/security.cjs');
const {createAppleWidgetRegistration} = require('../common/apple_widget_registration.cjs');
const installation='A'.repeat(43), epoch=hash(JSON.stringify(['invite',1]));
function fixture() {
  const store=new MemoryStore(); let now=1_800_000_000_000;
  const rows={
    'families/f':{childUid:'child',managerUids:['caregiver'],memberUids:['child','caregiver']},
    'users/child/family/current':{familyId:'f',role:'child'},
    'families/f/members/child':{role:'child'},
    'users/caregiver/family/current':{familyId:'f',role:'managingCaregiver'},
    'families/f/members/caregiver':{role:'managingCaregiver',invitationId:'invite',joinedAt:1},
    'families/f/glucoseConsent/current':{enabled:true,epoch:hash(JSON.stringify(['',0])),revision:1},
  };
  Object.entries(rows).forEach(([k,v])=>store.values.set(k,v));
  const rawService=createAppleWidgetRegistration({store,now:()=>now, ticketKey:Buffer.alloc(32,7), environment:'sandbox'});
    const authTime=now-1000;
    const service={...rawService,issueTicket:(uid,data)=>rawService.issueTicket(uid,data,authTime),register:(uid,data,ticket)=>rawService.register(uid,data,ticket,authTime)};
  const register=async (uid,data)=>service.register(uid,data,await service.issueTicket(uid,data));
  const data={installation,kind:'iphone',token:'ab'.repeat(32),counter:1,familyId:'f',epoch};
  return {store,service,register,data,advance:($)=>now+=$};
}
const allowed={accountAllowed:async()=>true};
test('grant requires active family and consent, is stored only as digest',async()=>{
  const {service,store,data,register}=fixture();
  const r=await register('caregiver',data);
  assert.equal(await service.check(r.grant,allowed),true);
  assert.equal(await service.check(r.grant),false);
  assert.equal(JSON.stringify([...store.values]).includes(r.grant),false);
  assert.equal(await service.check('B'.repeat(43),allowed),false);
  await assert.rejects(register('child',data),e=>e.code==='permission-denied');
  await assert.rejects(register('caregiver',{...data,glucose:99}),e=>e.code==='invalid-argument');
  store.values.get('families/f/glucoseConsent/current').revision=2;
  assert.equal(await service.check(r.grant,allowed),false);
});
test('rotation, delayed registration, cross-kind and revocation fence',async()=>{
  const {service,data,register}=fixture();
  const first=await register('caregiver',data);
  const watch=await register('caregiver',{...data,kind:'watch'});
  const next={...data,counter:2,token:'cd'.repeat(32)};
  const second=await register('caregiver',next);
  assert.equal(await service.check(first.grant,allowed),false);
  assert.equal(await service.check(second.grant,allowed),true);
  assert.equal(await service.revoke('caregiver',{installation,kind:'iphone',counter:1}),false);
  assert.equal(await service.revoke('caregiver',{installation,kind:'iphone',counter:3}),true);
  assert.equal(await service.check(second.grant,allowed),false);
  assert.equal(await service.check(watch.grant,allowed),true);
  await assert.rejects(register('caregiver',{...data,counter:2}),e=>e.code==='failed-precondition');
});
test('expiration and membership loss fail closed',async()=>{
  const {service,store,data,advance,register}=fixture();
  const r=await register('caregiver',data);
  store.values.delete('users/child/family/current');
  assert.equal(await service.check(r.grant,allowed),false);
  store.values.set('users/child/family/current',{familyId:'f',role:'child'});
  advance(86_400_000);
  assert.equal(await service.check(r.grant,allowed),false);
});

test('retired slots do not consume active capacity and expired tickets cannot resurrect',async()=>{
  const {service,store,data,register,advance}=fixture();
  const oldTicket=await service.issueTicket('caregiver',data);
  const first=await service.register('caregiver',data,oldTicket);
  assert.equal(await service.revoke('caregiver',{installation,kind:'iphone',counter:2}),true);
  for(let i=0;i<8;i++) await register('caregiver',{...data,installation:String(i).repeat(43)});
  await assert.rejects(register('caregiver',{...data,installation:'Z'.repeat(43)}),e=>e.code==='resource-exhausted');
  advance(86_400_000+6*60_000);
  const replacement=await register('caregiver',{...data,installation:'Z'.repeat(43)});
  assert.equal(await service.check(replacement.grant,allowed),true);
  assert.equal(await service.check(first.grant,allowed),false);
  await assert.rejects(service.register('caregiver',data,oldTicket),e=>e.code==='failed-precondition');
  assert.equal([...store.values.keys()].filter(k=>k.startsWith('appleGlucoseWidgets/')).length,1);
});

test('ticket binds consent revision, token and exact registration',async()=>{
  const {service,store,data}=fixture();
  const ticket=await service.issueTicket('caregiver',data);
  await assert.rejects(service.register('caregiver',{...data,token:'ef'.repeat(32)},ticket),e=>e.code==='failed-precondition');
  store.values.get('families/f/glucoseConsent/current').revision=2;
  await assert.rejects(service.register('caregiver',data,ticket),e=>e.code==='permission-denied');
});

test('admission is checked again after account verification', async () => {
  const {service,store,data,register}=fixture();
  const result=await register('caregiver',data);
  assert.equal(await service.check(result.grant,{accountAllowed:async()=>{
    store.values.get('families/f/glucoseConsent/current').enabled=false;
    return true;
  }}),false);
});

test('grant check rate limit is bounded and resets with server time', async () => {
  const {service,data,register,advance}=fixture();
  const r=await register('caregiver',data);
  for(let i=0;i<12;i++) assert.equal(await service.check(r.grant,allowed),true);
  await assert.rejects(service.check(r.grant,allowed),e=>e.code==='resource-exhausted');
  advance(60_000);
  assert.equal(await service.check(r.grant,allowed),true);
});

test('grant retains verified session time even when registration commits after auth revocation',async()=>{
  const {service,data,advance,store}=fixture();
  const ticket=await service.issueTicket('caregiver',data);
  const revokedAt=1_800_000_000_001;
  advance(2000);
  const result=await service.register('caregiver',data,ticket);
  const slot=store.values.get('appleGlucoseWidgets/caregiver/slots/'+installation+'-iphone');
  assert.ok(slot.issuedAt>revokedAt);
  assert.ok(slot.authTime<revokedAt);
  assert.equal(await service.check(result.grant,{accountAllowed:async(_,authenticationTime)=>authenticationTime>=revokedAt}),false);
});
