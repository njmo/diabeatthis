'use strict';
const {randomUUID} = require('node:crypto');
const {FamilyError, hash} = require('./security.cjs');
const DAY = 86400000;
const CHAT_PUSH_WINDOW_MS = 60000;
const CHAT_PUSH_LIMIT = 30;
const validId = value => typeof value === 'string' && /^[A-Za-z0-9_-]{1,128}$/.test(value);

function createChatNotifications({store, chat, messaging, now = Date.now}) {

  async function dispatchMessage(familyId, messageId, message) {
    if (![familyId, message?.conversationId, messageId].every(validId) || !message?.receipts) return;
    const createdAt = message.createdAt?.toMillis?.() ?? message.sentAt;
    if (!Number.isSafeInteger(createdAt)) return;
    const deliveries = await Promise.allSettled(Object.keys(message.receipts).map(async recipientUid => {
      const epoch = message.participants?.[recipientUid];
      if (![recipientUid, epoch].every(validId)) return;
      const jobId = hash(`${familyId}:${message.conversationId}:${messageId}:${recipientUid}`);
      const jobRef = store.doc(`familyChatNotificationJobs/${jobId}`);
      await store.runTransaction(async tx => {
        if ((await tx.get(jobRef)).exists) return;
        tx.set(jobRef, {familyId, conversationId: message.conversationId, messageId, recipientUid, epoch, createdAt,
          deleteAfter: new Date(createdAt + DAY)});
      });
      await dispatch(jobId);
    }));
    const failure = deliveries.find(delivery => delivery.status === 'rejected');
    if (failure) throw failure.reason;
  }

  async function dispatch(jobId) {
    if (!validId(jobId)) return;
    const ref = store.doc(`familyChatNotificationJobs/${jobId}`), leaseId = randomUUID();
    const delivery = await store.runTransaction(async tx => {
      const job = (await tx.get(ref)).data();
      if (!job || ['sent', 'cancelled'].includes(job.status)) return null;
      if (job.status === 'sending' && job.leaseUntil > now()) throw new Error('Chat dispatch in progress');
      if (![job.familyId, job.conversationId, job.messageId, job.recipientUid].every(validId) ||
          jobId !== hash(`${job.familyId}:${job.conversationId}:${job.messageId}:${job.recipientUid}`)) return null;
      const cancel = () => { tx.set(ref, {...job, status: 'cancelled', deleteAfter: new Date(now() + DAY)}); return null; };
      let state;
      try { state = await chat.scope(tx, job.recipientUid); }
      catch (error) { if (error instanceof FamilyError && ['permission-denied', 'failed-precondition'].includes(error.code)) return cancel(); throw error; }
      if (state.fid !== job.familyId || state.members[job.recipientUid].epoch !== job.epoch) return cancel();
      const message = (await tx.get(store.doc(`families/${job.familyId}/chat/${job.conversationId}/messages/${job.messageId}`))).data();
      if (message?.conversationId !== job.conversationId ||
          !chat.visible(message, state, job.recipientUid) || !message.receipts[job.recipientUid] ||
          !state.members[message.senderUid] || state.members[message.senderUid].epoch !== message.participants[message.senderUid] || !state.preferences[message.senderUid].enabled) return cancel();
      const sdkSlots = await tx.get(store.collection(`familyPushDevices/${job.recipientUid}/slots`));
      const sdkDevice = row => {
        const value = row.data();
        return {id: `sdk:${row.id}`, ...value, ref: row.ref,
          generation: hash(`${value.installationId}:${value.counter}:${value.token}`)};
      };
      const eligible = [...new Map(sdkSlots.docs.map(sdkDevice)
        .filter(device => device.familyId === state.fid && device.epoch === job.epoch)
        .map(device => [device.token, device])).values()].filter(device => device.chatPush === true);
      const completed = (job.completed ?? []).filter(mark => eligible.some(device => device.id === mark.id && device.generation === mark.generation));
      const tokens = eligible.filter(device => !completed.some(mark => mark.id === device.id && mark.generation === device.generation));
      let validUntil = message.kind === 'lowTreatment' ? message.treatment.validUntil : now() + DAY;
      if (message.kind === 'familyRequest') {
        if (!validId(message.requestId)) return cancel();
        const request = (await tx.get(store.doc(`families/${job.familyId}/requests/${message.requestId}`))).data();
        if (request?.status !== 'pending' || request.recipientUid !== job.recipientUid ||
            request.recipientEpoch !== job.epoch) return cancel();
        validUntil = request.expiresAt?.toMillis?.() ?? 0;
      }
      const ttl = Math.min(DAY, validUntil - now(), (chat.expiresAt(message, state.policy) ?? now() + DAY) - now());
      if (ttl <= 0 || !eligible.length) return cancel();
      if (!tokens.length) { tx.set(ref, {...job, completed, status: 'sent', sentAt: now(), deleteAfter: new Date(now() + DAY)}); return null; }
      let pushBudgetGranted = job.pushBudgetGranted === true;
      if (!pushBudgetGranted && ['text', 'question', 'answer'].includes(message.kind ?? 'text')) {
        const budgetRef = store.doc(`familyRateLimits/${hash(JSON.stringify([
          'chat-push', job.familyId, message.senderUid, job.recipientUid,
        ]))}`);
        const previous = (await tx.get(budgetRef)).data();
        const time = now();
        const sameWindow = previous && time < previous.start + CHAT_PUSH_WINDOW_MS;
        const count = sameWindow ? previous.count + 1 : 1;
        if (count > CHAT_PUSH_LIMIT) return cancel();
        tx.set(budgetRef, {
          start: sameWindow ? previous.start : time,
          count,
          deleteAfter: new Date(time + DAY),
        });
        pushBudgetGranted = true;
      }
      tx.set(ref, {...job, completed, pushBudgetGranted, status: 'sending', leaseId, leaseUntil: now() + 120000});
      const conversationId = job.conversationId;
      return {tokens, ttl, conversationId, conversationOnlySupported: (message.kind ?? 'text') === 'text', messageId: job.messageId, data: {
        type: 'familyChat', uid: job.recipientUid, familyId: job.familyId, epoch: job.epoch,
      }};
    });
    if (!delivery) return;
    try {
      let retry = false;
      const completed = [];
      const invalid = [];
      const conversationOnly = device => device.messageReferencePush !== true
        && delivery.conversationOnlySupported && device.conversationPush === true;
      const groups = [
        [delivery.tokens.filter(device => !conversationOnly(device)), 'reference'],
        [delivery.tokens.filter(conversationOnly), 'conversation'],
      ];
      for (const [tokens, mode] of groups) {
        if (!tokens.length) continue;
        let result;
        try {
          result = await messaging.sendEachForMulticast({
            tokens: tokens.map(device => device.token),
            data: {
              ...delivery.data,
              conversationId: delivery.conversationId,
              ...(mode !== 'conversation' ? {messageId: delivery.messageId} : {}),
            },
            android: {
              priority: 'high', ttl: delivery.ttl,
              ...(mode === 'conversation' ? {notification: {
                title: 'Diabeatthis', bodyLocKey: 'family_chat_new_message', tag: delivery.conversationId,
              }} : {}),
            },
            apns: {
              headers: {'apns-push-type': 'alert', 'apns-expiration': String(Math.floor((now() + delivery.ttl) / 1000))},
              payload: {aps: {alert: {title: 'Diabeatthis', locKey: 'FAMILY_CHAT_NEW_MESSAGE'}, sound: 'default'}},
            },
          });
        } catch (_) {
          retry = true;
          continue;
        }
        if (result.responses.length !== tokens.length) retry = true;
        for (const [index, response] of result.responses.entries()) {
          const device = tokens[index];
          if (!device) { retry = true; continue; }
          if (response.success) { completed.push({id: device.id, generation: device.generation}); continue; }
          if (['messaging/registration-token-not-registered', 'messaging/invalid-registration-token'].includes(response.error?.code)) {
            invalid.push(device);
          } else retry = true;
        }
      }
      // Keep known acceptances even if subsequent device cleanup fails.
      await store.runTransaction(async tx => {
        const current = (await tx.get(ref)).data();
        if (current?.leaseId === leaseId) tx.set(ref, {...current, completed: [...(current.completed ?? []), ...completed]});
      });
      for (const device of invalid) {
          const rebound = await store.runTransaction(async tx => {
            const current = (await tx.get(device.ref)).data();
            const generation = current && hash(`${current.installationId}:${current.counter}:${current.token}`);
            if (generation === device.generation) tx.delete(device.ref);
            return current && generation !== device.generation;
          });
          if (rebound) retry = true;
      }
      await store.runTransaction(async tx => {
        const current = (await tx.get(ref)).data();
        if (current?.leaseId === leaseId) tx.set(ref, {...current, status: retry ? 'pending' : 'sent', leaseUntil: 0, sentAt: retry ? null : now(), deleteAfter: new Date(now() + DAY)});
      });
      if (retry) throw new Error('Chat notification temporarily unavailable');
    } catch (error) {
      await store.runTransaction(async tx => {
        const current = (await tx.get(ref)).data();
        if (current?.leaseId === leaseId) tx.set(ref, {...current, status: 'pending', leaseUntil: 0});
      });
      throw error;
    }
  }
  return {dispatch, dispatchMessage};
}
module.exports = {createChatNotifications};
