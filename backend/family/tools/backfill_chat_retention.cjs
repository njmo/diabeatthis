'use strict';

const {initializeApp} = require('firebase-admin/app');
const {getFirestore} = require('firebase-admin/firestore');
const {createChatRetention} = require('../common/chat_retention.cjs');

async function main() {
  const [projectId, confirmation] = process.argv.slice(2);
  if (!projectId || confirmation !== '--apply') {
    throw new Error('Usage: node tools/backfill_chat_retention.cjs PROJECT_ID --apply');
  }
  const store = getFirestore(initializeApp({projectId}));
  const retention = createChatRetention({store});
  for await (const snapshot of store.collection('families').stream()) {
    const policy = await snapshot.ref.collection('chatConfig').doc('current').get();
    await retention.onPolicyChanged(snapshot.id, policy.data()?.revision ?? 0);
  }
}

main().catch(error => {
  console.error(error);
  process.exitCode = 1;
});
