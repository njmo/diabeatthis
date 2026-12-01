'use strict';

const {hash} = require('./security.cjs');

const day = 86400000;
const periods = {day, week: 7 * day, month: 30 * day, unlimited: null};
const millis = value => value?.toMillis?.() ?? value;

function messageDeadline(message, policy) {
  const time = millis(message.createdAt) ?? message.sentAt;
  if (!Number.isSafeInteger(time)) return undefined;
  const width = periods[policy.retention ?? 'week'];
  const anchor = millis(policy.cycleStartedAt);
  const cutoff = Math.max(policy.retiredBefore ?? 0,
    width && Number.isSafeInteger(anchor) ? anchor - width : 0);
  if (time < cutoff) return 0;
  return width == null ? null : Math.min(time + width,
    Number.isSafeInteger(anchor)
      ? anchor + (Math.floor(Math.max(0, time - anchor) / width) + 1) * width
      : Infinity);
}

function createChatRetention({store, now = Date.now}) {
  async function reconcile(familyId, ref, expectedRevision, expectedSender) {
    const family = store.doc(`families/${familyId}`);
    return store.runTransaction(async txn => {
      const policy = (await txn.get(family.collection('chatConfig').doc('current'))).data() ?? {};
      if (expectedRevision != null && (policy.revision ?? 0) !== expectedRevision) return 'superseded';
      const canonical = await txn.get(ref);
      const message = canonical.data();
      if (!message || (expectedSender != null && message.senderUid !== expectedSender)) return 'deleted';
      const deadline = messageDeadline(message, policy);
      if (deadline === undefined) return 'keep';
      const copies = [];
      if (message.conversationId !== 'family') {
        copies.push(family.collection('privateChatMessageRefs').doc(ref.id));
      } else {
        copies.push(family.collection('chatRetentionRefs').doc(ref.id));
      }
      const jobs = [];
      for (const [uid, epoch] of Object.entries(message.participants ?? {})) {
        const inbox = family.collection('chatInboxes').doc(hash(`${uid}:${epoch}`));
        copies.push(inbox.collection('chatMessageIndex').doc(ref.id),
          inbox.collection('messageBodies').doc(ref.id));
        jobs.push(store.doc(`familyChatNotificationJobs/${hash(`${familyId}:${message.conversationId}:${ref.id}:${uid}`)}`));
      }
      if (deadline != null && deadline <= now()) {
        const jobRows = jobs.length ? await txn.getAll(...jobs) : [];
        txn.delete(ref);
        for (const copy of copies) txn.delete(copy);
        for (const row of jobRows) {
          const job = row.data();
          if (job?.familyId === familyId && job.conversationId === message.conversationId && job.messageId === ref.id) txn.delete(row.ref);
        }
        return 'deleted';
      }
      const documents = [canonical];
      if (copies.length) documents.push(...await txn.getAll(...copies));
      for (const document of documents) {
        if (!document.exists) continue;
        const existing = document.data().retentionDeleteAfter;
        if ((millis(existing) ?? null) === deadline) continue;
        txn.update(document.ref, {retentionDeleteAfter: deadline == null ? null : new Date(deadline)});
      }
      return 'keep';
    });
  }

  async function onPolicyChanged(familyId, revision) {
    const policy = await store.doc(`families/${familyId}/chatConfig/current`).get();
    const config = policy.data() ?? {};
    if ((config.revision ?? 0) !== revision) return;
    const conversations = await store.collection(`families/${familyId}/chat`).listDocuments();
    // Process the affected history first, then refresh the TTL on surviving messages.
    const width = periods[config.retention ?? 'week'];
    const anchor = millis(config.cycleStartedAt);
    const floor = Math.max(config.retiredBefore ?? 0,
      width && Number.isSafeInteger(anchor) ? anchor - width : 0);
    for (const conversation of conversations) {
      const messages = conversation.collection('messages');
      const byCreation = messages.orderBy('createdAt');
      const queries = [
        ...(floor > 0 ? [byCreation.where('createdAt', '<', new Date(floor))] : []),
        floor > 0 ? byCreation.where('createdAt', '>=', new Date(floor)) : byCreation,
      ];
      for (const base of queries) {
        let cursor;
        while (true) {
          const page = await (cursor ? base.startAfter(cursor) : base).limit(80).get();
          if (page.empty) break;
          for (let i = 0; i < page.docs.length; i += 8) {
            const results = await Promise.all(page.docs.slice(i, i + 8)
              .map(snapshot => reconcile(familyId, snapshot.ref, revision)));
            if (results.includes('superseded')) return;
          }
          cursor = page.docs.at(-1);
        }
      }
    }
  }
  return {onPolicyChanged, reconcile};
}

module.exports = {createChatRetention, messageDeadline};
