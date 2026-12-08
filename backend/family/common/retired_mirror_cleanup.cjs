'use strict';

const mirrorContract = require('./mirror_contract.json');
const kinds = [...Object.keys(mirrorContract), 'mealWizardLinks', 'mealAdvisorResults', 'stressEvents'];
const sourceIdPattern = /^[a-f0-9]{32}$/;
const pageSize = 200;

/// A reset retires a source atomically. Only trusted server maintenance may
/// enumerate retired documents: clients must not regain access to old payloads.
/// Each transaction rechecks the current pointer before deleting a bounded page.
async function cleanupRetiredMirror({store, familyId, before, after}) {
  const oldId = before?.sourceId;
  const newId = after?.sourceId;
  if (!sourceIdPattern.test(oldId ?? '') || !sourceIdPattern.test(newId ?? '') ||
      oldId === newId || typeof before?.ownerUid !== 'string' || before.ownerUid !== after?.ownerUid) return;
  const family = store.doc(`families/${familyId}`);
  const pointer = family.collection('mirror').doc('source');
  const replacement = family.collection('typedMirrorControls').doc(newId);
  // The replacement must have been a genuine committed reset, not merely a
  // source notification or unrelated update. The grant is retained as a fence.
  if ((await replacement.get()).data()?.previousSourceId !== oldId) return;
  for (const kind of kinds) {
    while (true) {
      const result = await store.runTransaction(async transaction => {
        // The retired grant is immutable; check it once above. Keep the
        // pointer and matching document versions in the transaction because
        // a new generation may reuse an existing document ID while we clean.
        const currentSource = (await transaction.get(pointer)).data();
        if (!currentSource || currentSource.ownerUid !== before.ownerUid ||
            currentSource.sourceId === oldId) return null;
        const query = family.collection(`entries/data/${kind}`)
          .where('sourceId', '==', oldId).select('sourceId').limit(pageSize);
        const page = await transaction.get(query);
        for (const row of page.docs) transaction.delete(row.ref);
        return page.size;
      });
      if (result == null) return;
      if (result < pageSize) break;
    }
  }
  // Delete only obsolete proof metadata. Keep the retired grant as a durable
  // generation fence so its source ID cannot be reused.
  await store.runTransaction(async transaction => {
    const current = await transaction.get(pointer);
    if (current.data()?.ownerUid === before.ownerUid && current.data()?.sourceId !== oldId) {
      transaction.delete(family.collection('typedMirrorDeleteProofs').doc(oldId));
    }
  });
}

module.exports = {cleanupRetiredMirror};
