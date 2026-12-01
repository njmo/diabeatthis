'use strict';

const {hash} = require('../../common/security.cjs');

const requestPath = 'families/family/requests/request';
const epoch = hash(JSON.stringify(['', 0]));

function decisionRequest({status = 'pending', deadline = 3000, sourceId = 'current', ...overrides} = {}) {
  return {type: 'mealDecision', senderUid: 'child', senderEpoch: epoch,
    recipientUid: 'carer', recipientEpoch: epoch, status,
    expiresAt: new Date(deadline), details: {sourceId}, ...overrides};
}

function useFirestoreTimestamps(store) {
  const runTransaction = store.runTransaction.bind(store);
  store.runTransaction = action => runTransaction(tx => action({...tx, get: async ref => {
    const snapshot = await tx.get(ref);
    const data = ref.path === requestPath ? snapshot.data() : null;
    return data ? {...snapshot, data: () => ({...data, expiresAt: {
      toMillis: () => data.expiresAt.getTime(),
    }})} : snapshot;
  }}));
}

module.exports = {requestPath, epoch, decisionRequest, useFirestoreTimestamps};
