'use strict';
const {familyMembershipPath} = require('./family_membership_path.cjs');
const {createHash, randomUUID} = require('node:crypto');
const DISPATCH_LEASE_MS = 120000;
const DISPATCH_RETENTION_MS = 24 * 60 * 60 * 1000;
const validId = value => typeof value === 'string' && /^[A-Za-z0-9_-]{1,128}$/.test(value);

function createDecisionNotifications({store, messaging, now = Date.now}) {
  async function dispatch(jobId, job) {
    const {familyId, childUid, recipientUid, requestId} = job || {};
    if (![jobId, familyId, childUid, recipientUid, requestId].every(validId)) return;
    const marker = store.doc(`familyMealDecisionDispatches/${jobId}`);
    const leaseId = randomUUID();
    const result = await store.runTransaction(async tx => {
      const previous = (await tx.get(marker)).data();
      if (previous?.status === 'sent') return null;
      if (previous?.status === 'sending' && previous.leaseUntil > now()) throw new Error('Notification delivery is already in progress');
      const request = (await tx.get(store.doc(`families/${familyId}/requests/${requestId}`))).data();
      if (request?.type !== 'mealDecision' || request.senderUid !== childUid) return null;
      const childResponse = job.kind === 'response' && childUid === recipientUid;
      const recipientEpoch = childResponse ? request.senderEpoch :
        request.eligibleCaregiverKeys
          ? request.eligibleCaregiverKeys.find(key => key.startsWith(`${recipientUid}:`))?.slice(recipientUid.length + 1)
          : request.recipientUid === recipientUid ? request.recipientEpoch : null;
      const deadline = request.expiresAt?.toMillis?.() ?? 0;
      const deliveryStates = childResponse ? ['answered', 'rejected'] : ['pending'];
      if (!validId(recipientEpoch) || !deliveryStates.includes(request.status) || deadline <= now()) return null;
      if (childResponse) {
        const sourceId = request.details?.sourceId;
        if (!validId(sourceId) || (await tx.get(store.doc(`families/${familyId}/mirror/source`))).data()?.sourceId !== sourceId) return null;
      }
      const family = (await tx.get(store.doc(`families/${familyId}`))).data();
      const account = (await tx.get(store.doc(familyMembershipPath(recipientUid)))).data();
      const member = (await tx.get(store.doc(`families/${familyId}/members/${recipientUid}`))).data();
      if (family?.childUid !== childUid || !family.memberUids?.includes(recipientUid) || account?.familyId !== familyId) return null;
      if (createHash('sha256').update(JSON.stringify([member?.invitationId ?? '', member?.joinedAt ?? 0])).digest('hex') !== recipientEpoch) return null;
      if (childResponse ? account.role !== 'child' || member?.role !== 'child' : !family.managerUids?.includes(recipientUid) || account.role !== 'managingCaregiver' || member?.role !== 'managingCaregiver') return null;
      const sdkSlots = (await tx.get(store.collection(`familyPushDevices/${recipientUid}/slots`))).docs;
      const byToken = new Map();
      for (const doc of sdkSlots) {
        const {familyId: deviceFamily, epoch, token, installationId, counter, decisionPush} = doc.data();
        if (deviceFamily === familyId && epoch === recipientEpoch && typeof token === 'string') {
          byToken.set(token, {ref: doc.ref, token, installationId, counter, enabled: decisionPush === true});
        }
      }
      const tokens = [...byToken.values()].filter(device => device.enabled);
      const deleteAfter = new Date(deadline + DISPATCH_RETENTION_MS);
      tx.set(marker, {status: 'sending', leaseId, leaseUntil: now() + DISPATCH_LEASE_MS, deleteAfter});
      return {tokens, deadline, deleteAfter};
    });
    if (!result) return;
    try {
      const ttl = result.deadline - now();
      const sent = result.tokens.length && ttl > 0 ? await messaging.sendEachForMulticast({tokens: result.tokens.map(device => device.token), data: {requestId}, android: {priority: 'high', ttl},
        apns: {
          headers: {'apns-push-type': 'alert', 'apns-expiration': String(Math.floor(result.deadline / 1000))},
          payload: {aps: {alert: {title: 'Diabeatthis', locKey: 'MEAL_DECISION_REQUEST'}, sound: 'default'}},
        },
      }) : null;
      /* Process individual errors; successful recipients are deduplicated by notification ID. */
     
      let transient = false;
      for (const [index, response] of (sent?.responses || []).entries()) {
        const device = result.tokens[index];
        if (!device) continue;
        if (response.success) continue;
        if (['messaging/registration-token-not-registered', 'messaging/invalid-registration-token'].includes(response.error?.code)) {
          await store.runTransaction(async tx => {
            const current = (await tx.get(device.ref)).data();
            if (current?.token === device.token &&
                current.installationId === device.installationId && current.counter === device.counter) {
              tx.delete(device.ref);
            }
          });
        } else {
          transient = true;
        }
      }
      if (transient) throw new Error('Notification delivery temporarily unavailable');
      await store.runTransaction(async tx => {
        const current = (await tx.get(marker)).data();
        if (current?.leaseId === leaseId && current.status === 'sending') {
          tx.set(marker, {status: 'sent', sentAt: now(), deleteAfter: result.deleteAfter});
        }
      });
    } catch (error) {
      await store.runTransaction(async tx => {
        const current = (await tx.get(marker)).data();
        if (current?.leaseId === leaseId && current.status === 'sending') tx.delete(marker);
      });
      throw error;
    }
  }
  return {dispatch};
}
module.exports = {createDecisionNotifications};
