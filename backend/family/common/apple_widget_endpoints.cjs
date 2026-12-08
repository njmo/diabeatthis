'use strict';
const {FamilyError, requireGoogle, profile, exact} = require('./security.cjs');

function bounded(operation, timeoutMs=5_000) {
  let timer;
  return Promise.race([Promise.resolve().then(operation),new Promise((_,reject)=>{
    timer=setTimeout(()=>reject(new Error('Operation timeout')),timeoutMs);
  })]).finally(()=>clearTimeout(timer));
}

// Keep the public HTTP adapter small. It receives no Nightscout credentials,
// glucose data or user identity and returns only an admission bit.
function createAppleWidgetEndpoints({service, auth, enabled=()=>false}) {
  async function verifiedUid(request) {
    if (!enabled()) throw new FamilyError('failed-precondition');
    const uid=requireGoogle(request);
    const bearer=request.rawRequest?.headers?.authorization;
    if(typeof bearer!=='string'||!bearer.startsWith('Bearer ')) throw new FamilyError('unauthenticated');
    const verified=await bounded(()=>auth.verifyIdToken(bearer.slice(7),true));
    if(verified.uid!==uid || !Number.isSafeInteger(verified.auth_time) || verified.auth_time <= 0) throw new FamilyError('unauthenticated');
    const authTime = verified.auth_time * 1000;
    if (!await accountAllowed(uid, authTime)) throw new FamilyError("unauthenticated");
    return {uid, authTime};
  }
  async function accountAllowed(uid, issuedAt) {
    try {
      const user = await bounded(()=>auth.getUser(uid));
      profile(user);
      const notBefore = Date.parse(user.tokensValidAfterTime ?? '');
      return Number.isSafeInteger(issuedAt) && Number.isFinite(notBefore) && notBefore <= issuedAt;
    } catch (error) {
      if (error instanceof FamilyError || error?.code === "auth/user-not-found") return false;
      throw error;
    }
  }
  return {
    accountAllowed,
    verifyCaller: verifiedUid,
    issue: async request => {
      const {uid,authTime}=await verifiedUid(request);
      return {ticket:await service.issueTicket(uid,request.data,authTime)};
    },
    register: async request => {
      const {uid,authTime}=await verifiedUid(request);
      exact(request.data,['registration','ticket']);
      return service.register(uid,request.data.registration,request.data.ticket,authTime);
    },
    revoke: async request => ({revoked:await service.revoke((await verifiedUid(request)).uid,request.data)}),
    check: async (req,res) => {
      res.set('Cache-Control','no-store, max-age=0');
      res.set('Pragma','no-cache');
      res.set('X-Content-Type-Options','nosniff');
      const grant=typeof req.headers?.authorization==='string' && /^Bearer [A-Za-z0-9_-]{43}$/.test(req.headers.authorization)
        ? req.headers.authorization.slice(7) : null;
      if(!enabled() || req.method!=='POST' || !grant ||
          (req.rawBody?.length ?? 0)>2 || Object.keys(req.query ?? {}).length!==0) {
        res.status(403).json({allowed:false});return;
      }
      try {
        const allowed=await service.check(grant,{accountAllowed});
        res.status(allowed?200:403).json({allowed});
      } catch (error) { res.status(error instanceof FamilyError && error.code === "resource-exhausted" ? 429 : 503).json({allowed:false}); }
    },
  };
}
module.exports={createAppleWidgetEndpoints,bounded};
