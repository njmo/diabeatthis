'use strict';
const {hash, secret, FamilyError, exact} = require('./security.cjs');
const {createHmac, timingSafeEqual} = require('node:crypto');
const {familyMembershipPath} = require('./family_membership_path.cjs');
const validId = value => typeof value === 'string' && /^[A-Za-z0-9_-]{1,128}$/.test(value);
const opaque = value => typeof value === 'string' && /^[A-Za-z0-9_-]{43}$/.test(value);
const tokenValid = value => typeof value === 'string' && /^(?:[a-fA-F0-9]{2}){16,128}$/.test(value);
const kindValid = value => value === 'iphone' || value === 'watch';
const counterValid = value => Number.isSafeInteger(value) && value > 0;
const epochOf = member => hash(JSON.stringify([member.invitationId ?? '', member.joinedAt ?? 0]));
const grantTTL = 24 * 60 * 60_000;
const maxSlots = 8;
const maxRecords = 64;
const ticketTTL = 2 * 60_000;
const fenceRetention = 5 * 60_000;
const environmentValid = value => value === 'sandbox' || value === 'production';

async function admission(tx, store, uid) {
  if (!validId(uid)) return null;
  const account = (await tx.get(store.doc(familyMembershipPath(uid)))).data();
  if (!validId(account?.familyId) || account.role !== 'managingCaregiver') return null;
  const familyId = account.familyId;
  const family = (await tx.get(store.doc(`families/${familyId}`))).data();
  if (!validId(family?.childUid) || family.childUid === uid || !Array.isArray(family.memberUids) ||
      family.memberUids.length > 6 || !family.memberUids.includes(uid) || !family.memberUids.includes(family.childUid) ||
      !Array.isArray(family.managerUids) || !family.managerUids.includes(uid)) return null;
  const member = (await tx.get(store.doc(`families/${familyId}/members/${uid}`))).data();
  const childAccount = (await tx.get(store.doc(familyMembershipPath(family.childUid)))).data();
  const child = (await tx.get(store.doc(`families/${familyId}/members/${family.childUid}`))).data();
  const consent = (await tx.get(store.doc(`families/${familyId}/glucoseConsent/current`))).data();
  if (member?.role !== 'managingCaregiver' || childAccount?.familyId !== familyId || childAccount.role !== 'child' ||
      child?.role !== 'child' || consent?.enabled !== true || consent.epoch !== epochOf(child) ||
      !counterValid(consent.revision)) return null;
  return {familyId, epoch: epochOf(member), childEpoch: consent.epoch, consentRevision: consent.revision};
}

// This service is server-only. Its caller must separately verify Firebase Auth,
// revoked/disabled accounts and App Check before invoking register/revoke.
// A grant authenticates a single read-admission check, not any health API.
function createAppleWidgetRegistration({store, ticketKey, environment, now = Date.now, makeSecret = secret}) {
  if (!(typeof ticketKey === 'string' || Buffer.isBuffer(ticketKey)) ||
      Buffer.byteLength(ticketKey) < 32 || !environmentValid(environment)) throw new Error('Invalid widget registration configuration');
  const slotPath = (uid, installation, kind) => `appleGlucoseWidgets/${uid}/slots/${installation}-${kind}`;
  const grantPath = digest => `appleGlucoseWidgetGrants/${digest}`;
  const signature = input => createHmac('sha256', ticketKey).update('widget-registration-v1:').update(input).digest();
  function validateRegistration(uid, data) {
    exact(data, ['installation', 'kind', 'token', 'counter', 'familyId', 'epoch']);
    if (!validId(uid) || !opaque(data.installation) || !kindValid(data.kind) || !tokenValid(data.token) ||
        !counterValid(data.counter) || !validId(data.familyId) || typeof data.epoch !== 'string' ||
        !/^[a-f0-9]{64}$/.test(data.epoch)) throw new FamilyError('invalid-argument');
  }
  function binding(uid, data) {
    return hash(JSON.stringify([uid, data.installation, data.kind, data.token.toLowerCase(),
      data.counter, data.familyId, data.epoch, environment]));
  }
  function readTicket(uid, data, ticket, authTime) {
    if (typeof ticket !== 'string' || ticket.length > 1024) return null;
    const parts = ticket.split('.');
    if (parts.length !== 2 || !/^[A-Za-z0-9_-]+$/.test(parts[0]) || !opaque(parts[1])) return null;
    const signed = Buffer.from(parts[1], 'base64url');
    if (signed.length !== 32 || !timingSafeEqual(signed, signature(parts[0]))) return null;
    try {
      const claims = JSON.parse(Buffer.from(parts[0], 'base64url').toString('utf8'));
      if (claims.binding !== binding(uid, data) || claims.authTime !== authTime || !counterValid(authTime) || authTime > now() || !Number.isSafeInteger(claims.issuedAt) ||
          claims.issuedAt > now() || now() - claims.issuedAt >= ticketTTL ||
          !counterValid(claims.consentRevision)) return null;
      return claims;
    } catch (_) { return null; }
  }
  // Authenticated, App-Checked foreground request. Produces a short-lived
  // capability tied to this exact registration, not a reusable authorization.
  async function issueTicket(uid, data, authTime) {
    validateRegistration(uid, data);
    if (!counterValid(authTime) || authTime > now()) throw new FamilyError("unauthenticated");
    return store.runTransaction(async tx => {
      const current = await admission(tx, store, uid);
      if (!current || current.familyId !== data.familyId || current.epoch !== data.epoch) throw new FamilyError('permission-denied');
      const previous = (await tx.get(store.doc(slotPath(uid, data.installation, data.kind)))).data();
      if ((previous?.counter ?? 0) >= data.counter) throw new FamilyError('failed-precondition');
      const encoded = Buffer.from(JSON.stringify({binding:binding(uid,data), issuedAt:now(), authTime,
        childEpoch:current.childEpoch, consentRevision:current.consentRevision})).toString('base64url');
      return `${encoded}.${signature(encoded).toString('base64url')}`;
    });
  }
  async function records(tx, uid) {
    const slots = await tx.get(store.collection(`appleGlucoseWidgets/${uid}/slots`).limit(maxRecords + 1));
    if (slots.docs.length > maxRecords) throw new FamilyError('resource-exhausted');
    const stamp = now();
    return {
      active: slots.docs.filter(doc => { const row=doc.data(); return row.digest && row.expiresAt > stamp; }),
      retained: slots.docs.filter(doc => { const row=doc.data(); return (row.purgeAt ?? Number.MAX_SAFE_INTEGER) > stamp; }),
      expired: slots.docs.filter(doc => { const row=doc.data(); return Number.isSafeInteger(row.purgeAt) && row.purgeAt <= stamp; }),
    };
  }
  function cleanup(tx, slots, except) {
    for (const doc of slots.expired) {
      if (doc.ref.path === except.path) continue;
      const row = doc.data();
      if (row.digest) tx.delete(store.doc(grantPath(row.digest)));
      tx.delete(doc.ref);
    }
  }
  async function register(uid, data, ticket, authTime) {
    validateRegistration(uid, data);
    if (!readTicket(uid, data, ticket, authTime)) throw new FamilyError('failed-precondition');
    const grant = makeSecret();
    if (!opaque(grant)) throw new Error('Invalid grant generator');
    const digest = hash(grant), ref = store.doc(slotPath(uid, data.installation, data.kind));
    return store.runTransaction(async tx => {
      const claims = readTicket(uid, data, ticket, authTime);
      if (!claims) throw new FamilyError('failed-precondition');
      const current = await admission(tx, store, uid);
      if (!current || current.familyId !== data.familyId || current.epoch !== data.epoch ||
          current.childEpoch !== claims.childEpoch || current.consentRevision !== claims.consentRevision) throw new FamilyError('permission-denied');
      const previous = (await tx.get(ref)).data();
      if ((previous?.counter ?? 0) >= data.counter || (previous?.revokedAt ?? -1) >= claims.issuedAt) throw new FamilyError('failed-precondition');
      const slots = await records(tx, uid);
      if (slots.active.filter(doc => doc.ref.path !== ref.path).length >= maxSlots ||
          slots.retained.filter(doc => doc.ref.path !== ref.path).length >= maxRecords) throw new FamilyError('resource-exhausted');
      const collision = (await tx.get(store.doc(grantPath(digest)))).data();
      if (collision) throw new Error('Grant collision');
      // Re-evaluate after asynchronous transaction reads (including retries).
      if (!readTicket(uid, data, ticket, authTime)) throw new FamilyError('failed-precondition');
      const issuedAt = now();
      const expiresAt = issuedAt + grantTTL;
      cleanup(tx, slots, ref);
      if (previous?.digest) tx.delete(store.doc(grantPath(previous.digest)));
      tx.set(ref, {...current, token:data.token.toLowerCase(), kind:data.kind, environment, counter:data.counter,
        digest, issuedAt, authTime, expiresAt, purgeAt:expiresAt + fenceRetention, purgeAfter:new Date(expiresAt + fenceRetention)});
      tx.set(store.doc(grantPath(digest)), {uid, installation:data.installation, kind:data.kind, counter:data.counter, issuedAt, authTime, expiresAt, purgeAfter:new Date(expiresAt)});
      return {grant, expiresAt};
    });
  }
  async function revoke(uid, data) {
    exact(data, ['installation', 'kind', 'counter']);
    if (!validId(uid) || !opaque(data.installation) || !kindValid(data.kind) || !counterValid(data.counter)) throw new FamilyError('invalid-argument');
    const ref = store.doc(slotPath(uid, data.installation, data.kind));
    return store.runTransaction(async tx => {
      const current = (await tx.get(ref)).data();
      if ((current?.counter ?? 0) >= data.counter) return false;
      const slots = await records(tx, uid);
      if (!current && slots.retained.length >= maxRecords) throw new FamilyError('resource-exhausted');
      cleanup(tx, slots, ref);
      if (current?.digest) tx.delete(store.doc(grantPath(current.digest)));
      const revokedAt = now();
      // A delayed ticket expires before the ordering tombstone can be purged.
      tx.set(ref, {counter:data.counter, revokedAt, purgeAt:revokedAt + fenceRetention, purgeAfter:new Date(revokedAt + fenceRetention)});
      return true;
    });
  }
  async function check(grant, {accountAllowed = async () => false} = {}) {
    if (!opaque(grant)) return false;
    const digest = hash(grant);
    const verify = (consume = false) => store.runTransaction(async tx => {
      const index = (await tx.get(store.doc(grantPath(digest)))).data();
      if (!index || !validId(index.uid) || !opaque(index.installation) || !kindValid(index.kind) ||
          !counterValid(index.authTime) || !Number.isSafeInteger(index.issuedAt) || !Number.isSafeInteger(index.expiresAt) || index.expiresAt <= now()) return null;
      const slot = (await tx.get(store.doc(slotPath(index.uid, index.installation, index.kind)))).data();
      if (!slot || slot.digest !== digest || slot.counter !== index.counter ||
          slot.expiresAt !== index.expiresAt || slot.issuedAt !== index.issuedAt || slot.authTime !== index.authTime || slot.environment !== environment) return null;
      const current = await admission(tx, store, index.uid);
      if (!current || Object.keys(current).some(k => current[k] !== slot[k]) || index.expiresAt <= now()) return null;
      if (consume) {
        const window = Math.floor(now() / 60_000);
        const count = index.rateWindow === window ? index.rateCount ?? 0 : 0;
        if (!Number.isSafeInteger(count) || count < 0 || count >= 12) throw new FamilyError("resource-exhausted");
        tx.update(store.doc(grantPath(digest)), {rateWindow:window,rateCount:count+1});
      }
      return {uid:index.uid,authTime:index.authTime};
    });
    const admitted = await verify(true);
    if (!admitted) return false;
    {
      // Firebase Auth lookup must be bounded by the caller, outside the
      // transaction. Recheck after it, so mid-flight revoke cannot be ignored.
      if (await accountAllowed(admitted.uid, admitted.authTime) !== true) return false;
    }
    const checked = await verify();
    return checked?.uid === admitted.uid && checked.authTime === admitted.authTime;
  }
  return {issueTicket, register, revoke, check};
}
module.exports = {createAppleWidgetRegistration, admission, fenceRetention};
