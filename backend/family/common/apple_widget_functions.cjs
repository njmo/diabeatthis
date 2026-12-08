'use strict';
const {onCall,onRequest,HttpsError}=require('firebase-functions/v2/https');
const {onDocumentWritten}=require('firebase-functions/v2/firestore');
const {defineSecret,defineBoolean,defineString}=require('firebase-functions/params');
const {createAppleWidgetRegistration}=require('./apple_widget_registration.cjs');
const {createAppleWidgetEndpoints,bounded}=require('./apple_widget_endpoints.cjs');
const {createWidgetBearer,createWidgetPushSender}=require('./apple_widget_push.cjs');
const {createWidgetHttp2Transport}=require('./apple_widget_http2.cjs');
const {createGlucoseSignalDispatcher}=require('./glucose_signal.cjs');
const {FamilyError,exact,profile}=require('./security.cjs');

// Opt-in staging/release configuration: no Apple transport while disabled.
const enabled=defineBoolean('APPLE_WIDGET_PUSH_ENABLED',{default:false});
const environment=defineString('APPLE_WIDGET_APNS_ENVIRONMENT',{default:'sandbox'});
const team=defineString('APPLE_WIDGET_APNS_TEAM_ID',{default:''});
const keyId=defineString('APPLE_WIDGET_APNS_KEY_ID',{default:''});
const appCheckId=defineString('APPLE_WIDGET_APP_CHECK_APP_ID',{default:''});
const ticketKey=defineSecret('APPLE_WIDGET_TICKET_KEY');
const apnsKey=defineSecret('APPLE_WIDGET_APNS_PRIVATE_KEY');

function createAppleWidgetFunctions({store,auth}) {
  let sender, senderConfig;
  const options={region:'europe-west1',maxInstances:4,concurrency:20,timeoutSeconds:30};
  function service() {
    return createAppleWidgetRegistration({store,ticketKey:ticketKey.value(),environment:environment.value()});
  }
  function endpoints() {return createAppleWidgetEndpoints({service:service(),auth,enabled:()=>enabled.value()});}
  async function countRegistration(uid) {
    const ref=store.doc(`appleGlucoseWidgetRate/${uid}`);
    return store.runTransaction(async tx=>{
      const now=Date.now(), window=Math.floor(now/60_000);
      const last=(await tx.get(ref)).data();
      const count=last?.window===window?last.count:0;
      if(!Number.isSafeInteger(count)||count<0||count>=20) return false;
      tx.set(ref,{window,count:count+1,purgeAfter:new Date(now+120_000)});return true;
    });
  }
  const registration=onCall({...options,enforceAppCheck:true,secrets:[ticketKey]},async request=>{
    try {
      if(!enabled.value() || !appCheckId.value() || request.app?.appId!==appCheckId.value()) throw new FamilyError('failed-precondition');
      exact(request.data,['operation','payload']);
      const action=request.data.operation;
      if(!['issue','register','revoke'].includes(action)) throw new FamilyError('invalid-argument');
      // Verify before any rate-limit write; the adapter verifies again before
      // changing admission state so an old caller cannot bypass membership.
      const client=endpoints();
      const {uid}=await client.verifyCaller(request);
      if(!await countRegistration(uid)) throw new FamilyError('resource-exhausted');
      return await client[action]({...request,data:request.data.payload});
    } catch(error) {
      if(error instanceof FamilyError) throw new HttpsError(error.code,'Widget registration not permitted');
      throw new HttpsError('unavailable','Widget registration temporarily unavailable');
    }
  });
  const check=onRequest({...options,secrets:[ticketKey],cors:false},async(req,res)=>{
    if(!enabled.value()) {res.set('Cache-Control','no-store');res.status(403).json({allowed:false});return;}
    try {await endpoints().check(req,res);} catch (_) {res.set('Cache-Control','no-store');res.status(503).json({allowed:false});}
  });
  const dispatch=onDocumentWritten({document:'families/{familyId}/glucoseSignal/current',region:'europe-west1',
    maxInstances:4,concurrency:10,timeoutSeconds:60,secrets:[apnsKey]},async event=>{
    if(!enabled.value())return;
    const at=event.data?.after?.data()?.at?.toMillis?.();
    const config=JSON.stringify([environment.value(),team.value(),keyId.value()]);
    if(!sender||senderConfig!==config){
      sender=createWidgetPushSender({environment:environment.value(),
        bearer:createWidgetBearer({team:team.value(),key:keyId.value(),privateKey:apnsKey.value()}),
        transport:createWidgetHttp2Transport()});senderConfig=config;
    }
    const run=createGlucoseSignalDispatcher({store,markerName:'glucoseAppleDispatch',
      widgetSender:sender,widgetEnvironment:environment.value(),widgetAccountAllowed:async (uid,authTime)=>{
        try{
          const user=await bounded(()=>auth.getUser(uid));profile(user);
          const notBefore=Date.parse(user.tokensValidAfterTime ?? '');
          return Number.isSafeInteger(authTime)&&Number.isFinite(notBefore)&&notBefore<=authTime;
        }catch(_){return false;}
      }});
    await run(event.params.familyId,at);
  });
  return {registerAppleGlucoseWidgetV1:registration,checkAppleGlucoseWidgetV1:check,dispatchAppleGlucoseWidget:dispatch};
}
module.exports={createAppleWidgetFunctions};
