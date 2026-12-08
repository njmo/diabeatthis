'use strict';
const test=require('node:test');
const assert=require('node:assert/strict');
const fs=require('node:fs');
const {initializeApp,deleteApp}=require('firebase-admin/app');
const {getFirestore}=require('firebase-admin/firestore');
const {initializeTestEnvironment,assertFails}=require('@firebase/rules-unit-testing');
const {doc,getDoc,setDoc}=require('firebase/firestore');
const {createAppleWidgetRegistration}=require('../../common/apple_widget_registration.cjs');
const {hash}=require('../../common/security.cjs');

test('WidgetKit real Firestore transaction fences concurrent register and revoke, then purges expired slots', async()=>{
  assert.ok(process.env.FIRESTORE_EMULATOR_HOST,'Refusing to run outside Firestore emulator');
  const projectId=`demo-apple-widget-${process.pid}`;
  const app=initializeApp({projectId},'apple-widget-transactions');
  const store=getFirestore(app);
  const env=await initializeTestEnvironment({projectId,firestore:{rules:fs.readFileSync('firestore.rules','utf8')}});
  try {
    const records={
      'families/f':{childUid:'child',memberUids:['child','parent'],managerUids:['parent']},
      'users/child/family/current':{familyId:'f',role:'child'},
      'users/parent/family/current':{familyId:'f',role:'managingCaregiver'},
      'families/f/members/child':{role:'child'},
      'families/f/members/parent':{role:'managingCaregiver'},
      'families/f/glucoseConsent/current':{enabled:true,epoch:hash(JSON.stringify(['',0])),revision:1},
    };
    await Promise.all(Object.entries(records).map(([path,value])=>store.doc(path).set(value)));
    let now=1_800_000_000_000;
    const rawService=createAppleWidgetRegistration({store,now:()=>now,ticketKey:Buffer.alloc(32,7),environment:'sandbox'});
    const authTime=now-1000;
    const service={...rawService,issueTicket:(uid,data)=>rawService.issueTicket(uid,data,authTime),register:(uid,data,ticket)=>rawService.register(uid,data,ticket,authTime)};
    const data={installation:'A'.repeat(43),kind:'iphone',token:'ab'.repeat(32),counter:1,familyId:'f',epoch:hash(JSON.stringify(['',0]))};
    const ticket=await service.issueTicket('parent',data);
    await Promise.allSettled([service.register('parent',data,ticket),service.revoke('parent',{installation:data.installation,kind:data.kind,counter:2})]);
    const ref=store.doc(`appleGlucoseWidgets/parent/slots/${data.installation}-iphone`);
    const retired=(await ref.get()).data();
    assert.equal(retired.counter,2);assert.equal(retired.token,undefined);
    await assert.rejects(service.register('parent',data,ticket),e=>e.code==='failed-precondition');
    const other=Array.from({length:9},(_,i)=>({...data,installation:String(i).repeat(43)}));
    const tickets=await Promise.all(other.map(value=>service.issueTicket('parent',value)));
    const attempts=await Promise.allSettled(other.map((value,i)=>service.register('parent',value,tickets[i])));
    assert.equal(attempts.filter(r=>r.status==='fulfilled').length,8);
    assert.equal((await store.collection('appleGlucoseWidgets/parent/slots').where('expiresAt','>',now).get()).size,8);
    now+=86_400_000+6*60_000;
    const next={...data,installation:'Z'.repeat(43)};
    const grant=await service.register('parent',next,await service.issueTicket('parent',next));
    assert.equal(await service.check(grant.grant,{accountAllowed:async()=>true}),true);
    assert.equal((await store.collection('appleGlucoseWidgets/parent/slots').get()).size,1);
    await assert.rejects(service.register('parent',data,ticket),e=>e.code==='failed-precondition');
    const client=env.authenticatedContext('parent',{email_verified:true,firebase:{sign_in_provider:'google.com'}}).firestore();
    await assertFails(getDoc(doc(client,`appleGlucoseWidgets/parent/slots/${next.installation}-iphone`)));
    await assertFails(setDoc(doc(client,'appleGlucoseWidgetGrants/'+hash(grant.grant)),{uid:'parent'}));
  } finally { await env.cleanup();await deleteApp(app); }
});
