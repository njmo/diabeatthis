'use strict';

const {hash} = require('./security.cjs');
const {messageDeadline} = require('./chat_retention.cjs');
const FAILED_EVENT_RETENTION_MS = 24 * 60 * 60 * 1000;

function notificationEventExpired(snapshot, now = Date.now()) {
  return snapshot?.createTime != null &&
    now >= snapshot.createTime.toMillis() + FAILED_EVENT_RETENTION_MS;
}

async function retainFailedNotificationEvent(snapshot) {
  if (!snapshot?.createTime) return;
  const deleteAfter = new Date(snapshot.createTime.toMillis() + FAILED_EVENT_RETENTION_MS);
  try {
    await snapshot.ref.update({deleteAfter}, {lastUpdateTime: snapshot.updateTime});
  } catch (error) {
    // A successful retry may have removed the event, or a prior failure
    // may already have written its original expiry.
    if (error.code !== 5 && error.code !== 9) throw error;
  }
}

const validId = value => typeof value === 'string' && /^[A-Za-z0-9_-]{1,128}$/.test(value);

function createFamilyNotificationDispatcher({store, chatNotifications, decisionNotifications, messaging, now = Date.now}) {
  return async function dispatch(eventId, event) {
    if (event?.type === 'chat' &&
        [event.familyId, event.conversationId, event.messageId, event.senderUid].every(validId) &&
        eventId === `chat:${event.familyId}:${event.messageId}`) {
      const ref = store.doc(`families/${event.familyId}/chat/${event.conversationId}/messages/${event.messageId}`);
      const message = (await ref.get()).data();
      if (message?.senderUid === event.senderUid &&
          event.conversationId === message.conversationId) {
        const policy = (await store.doc(`families/${event.familyId}/chatConfig/current`).get()).data() ?? {};
        const deadline = messageDeadline(message, policy);
        if (deadline != null && deadline <= now()) {
          await store.doc(`familyNotificationEvents/${eventId}`).delete();
          return;
        }
        const request = message.kind === 'familyRequest' && validId(message.requestId)
          ? (await store.doc(`families/${event.familyId}/requests/${message.requestId}`).get()).data() : null;
        if (request?.type === 'mealDecision') {
          const recipients = request.eligibleCaregiverKeys?.map(key => key.split(':')[0]) ?? [request.recipientUid];
          const deliveries = await Promise.allSettled([...new Set(recipients)].filter(validId).map(recipientUid =>
            decisionNotifications.dispatch(hash(request.eligibleCaregiverKeys ? `${eventId}:${recipientUid}` : eventId), {
              familyId: event.familyId, childUid: request.senderUid,
              recipientUid, requestId: message.requestId, kind: 'request',
            })));
          const failure = deliveries.find(delivery => delivery.status === 'rejected');
          if (failure) throw failure.reason;
        } else {
          await chatNotifications.dispatchMessage(event.familyId, event.messageId, message);
        }
      }
    } else if (event?.type === 'decisionResponse' &&
        [event.familyId, event.requestId].every(validId) &&
        eventId === `decision-response:${event.familyId}:${event.requestId}`) {
      const request = (await store.doc(`families/${event.familyId}/requests/${event.requestId}`).get()).data();
      if (request?.type === 'mealDecision') {
        await decisionNotifications.dispatch(hash(eventId), {
          familyId: event.familyId, childUid: request.senderUid, recipientUid: request.senderUid,
          requestId: event.requestId, kind: 'response',
        });
      }
    } else if (event?.type === 'familyJoin' &&
        [event.familyId, event.inviteId].every(validId) &&
        eventId === `join:${event.familyId}:${event.inviteId}`) {
      const {familyId, inviteId} = event;
      const result = await store.runTransaction(async tx => {
        if (!(await tx.get(store.doc(`familyNotificationEvents/${eventId}`))).exists) return null;
        const family = (await tx.get(store.doc(`families/${familyId}`))).data();
        const invite = (await tx.get(store.doc(`pairingInvites/${inviteId}`))).data();
        if (family?.activeInviteId !== inviteId || invite?.familyId !== familyId ||
            invite.state !== 'pending' || invite.expiresAt <= now()) return null;
        const tokens = new Set();
        for (const uid of family.managerUids) {
          if (!validId(uid) || !family.memberUids.includes(uid)) continue;
          const member = (await tx.get(store.doc(`families/${familyId}/members/${uid}`))).data();
          if (member?.role !== 'managingCaregiver') continue;
          const epoch = hash(JSON.stringify([member.invitationId ?? '', member.joinedAt ?? 0]));
          const slots = await tx.get(store.collection(`familyPushDevices/${uid}/slots`));
          for (const slot of slots.docs) {
            const device = slot.data();
            if (device.familyId === familyId && device.epoch === epoch &&
                (device.chatPush === true || device.decisionPush === true) &&
                typeof device.token === 'string') tokens.add(device.token);
          }
        }
        return {tokens: [...tokens], expiresAt: invite.expiresAt};
      });
      const ttl = result ? result.expiresAt - now() : 0;
      if (ttl > 0 && result.tokens.length) {
        const delivery = await messaging.sendEachForMulticast({tokens: result.tokens,
          data: {type: 'familyJoin', inviteId},
          notification: {title: 'Diabeatthis'},
          android: {ttl, collapseKey: 'family-join', notification: {
            bodyLocKey: 'family_join_pending', tag: `family-join:${inviteId}`,
          }},
          apns: {headers: {'apns-expiration': String(Math.floor(result.expiresAt / 1000)),
            'apns-collapse-id': 'family-join'}, payload: {aps: {alert: {title: 'Diabeatthis',
            locKey: 'FAMILY_JOIN_PENDING'}, sound: 'default'}}},
        });
        if (delivery.responses.some(response => !response.success &&
            !['messaging/registration-token-not-registered', 'messaging/invalid-registration-token']
              .includes(response.error?.code))) throw new Error('Family join push temporarily unavailable');
      }
    } else {
      return;
    }
    await store.doc(`familyNotificationEvents/${eventId}`).delete();
  };
}

module.exports = {
  createFamilyNotificationDispatcher,
  notificationEventExpired, retainFailedNotificationEvent,
};
