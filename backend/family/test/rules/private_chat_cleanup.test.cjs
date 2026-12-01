'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const {readFileSync} = require('node:fs');
const {resolve} = require('node:path');
const {assertFails, assertSucceeds, initializeTestEnvironment} = require('@firebase/rules-unit-testing');
const {collection, deleteDoc, doc, getDoc, getDocs, limit, query, setDoc, Timestamp, where, writeBatch} = require('firebase/firestore');
const {hash} = require('../../common/security.cjs');

test('SDK deletes only indexed private data of the retired membership', async () => {
  const environment = await initializeTestEnvironment({
    projectId: `demo-private-cleanup-${process.pid}`,
    firestore: {rules: readFileSync(resolve(__dirname, '../../firestore.rules'), 'utf8')},
  });
  const family = 'families/family';
  const conversationId = 'parent';
  const retiredOwner = hash('parent:retired');
  const newMember = {role: 'managingCaregiver', invitationId: 'new-invite', joinedAt: 1};
  const newEpoch = hash(JSON.stringify([newMember.invitationId, newMember.joinedAt]));
  const newOwner = hash(`parent:${newEpoch}`);
  const childEpoch = hash(JSON.stringify(['', 0]));
  const childOwner = hash(`child:${childEpoch}`);
  const job = `${family}/privateChatCleanup/${retiredOwner}`;
  const thread = owner => `${family}/chatInboxes/${owner}/threads/family`;
  const message = id => `${family}/chat/${id === 'group' ? 'family' : conversationId}/messages/${id}`;
  const reference = id => `${family}/privateChatMessageRefs/${id}`;
  const pending = (uid, id) => `${family}/chatRetentionQueue/${uid}/pending/${id}`;
  const pendingFor = id => ['child', 'parent'].map(uid => pending(uid, id));
  const copies = id => [retiredOwner, childOwner].flatMap(owner =>
    ['messageBodies', 'chatMessageIndex'].map(kind => `${family}/chatInboxes/${owner}/${kind}/${id}`));
  const retired = {conversationId, participants: {child: childEpoch, parent: 'retired'}, audience: [childOwner, retiredOwner]};
  const claims = {firebase: {sign_in_provider: 'google.com'}, email_verified: true};
  const child = environment.authenticatedContext('child', claims).firestore();
  const parent = environment.authenticatedContext('parent', claims).firestore();
  try {
    await environment.withSecurityRulesDisabled(async context => {
      const admin = context.firestore();
      const seed = {
        [family]: {childUid: 'child', memberUids: ['child', 'parent'], managerUids: ['parent']},
        [`${family}/members/child`]: {role: 'child'},
        'users/child/family/current': {familyId: 'family', role: 'child'},
        [`${family}/members/parent`]: newMember,
        'users/parent/family/current': {familyId: 'family', role: 'managingCaregiver'},
        [job]: {caregiverUid: 'parent', epoch: 'retired', conversationId},
        [`${family}/privateChatCleanup/${newOwner}`]: {caregiverUid: 'parent', epoch: newEpoch, conversationId},
        [message('retired')]: {...retired, targetUid: 'parent', text: 'private', createdAt: Timestamp.now(), caregiverEpoch: 'retired'},
        [message('current')]: {...retired, targetUid: 'parent', createdAt: Timestamp.now(), caregiverEpoch: newEpoch,
          participants: {child: childEpoch, parent: newEpoch}, audience: [childOwner, newOwner]},
        [message('group')]: {...retired, targetUid: 'family', conversationId: 'family', createdAt: Timestamp.now()},
        [reference('retired')]: retired,
        [reference('ttl-removed')]: retired,
        [pending('parent', 'retired')]: {conversationId},
        [pending('child', 'ttl-removed')]: {conversationId},
        [thread(retiredOwner)]: {targetUid: 'family'},
        [thread(childOwner)]: {targetUid: 'family'},
        [thread(newOwner)]: {targetUid: 'family'},
        ...Object.fromEntries([...copies('retired'), ...copies('group'), ...copies('ttl-removed')].map(path => [path, {}])),
      };
      await Promise.all(Object.entries(seed).map(([path, data]) => setDoc(doc(admin, path), data)));
    });
    const refs = db => query(collection(db, `${family}/privateChatMessageRefs`), where('audience', 'array-contains', retiredOwner), limit(40));
    const indexed = await assertSucceeds(getDocs(refs(child)));
    assert.deepEqual(indexed.docs.map(row => row.id), ['retired', 'ttl-removed']);
    assert.deepEqual((await assertSucceeds(getDocs(refs(parent)))).docs.map(row => row.id),
      ['retired', 'ttl-removed']);
    await assertFails(getDoc(doc(parent, message('retired'))));
    await assertFails(getDoc(doc(child, message('retired'))));
    await assertSucceeds(getDoc(doc(parent, message('current'))));
    await assertSucceeds(getDoc(doc(child, message('group'))));
    await assertFails(deleteDoc(doc(parent, message('retired'))));
    await assertFails(deleteDoc(doc(child, message('current'))));
    await assertFails(deleteDoc(doc(child, message('group'))));
    await assertFails(deleteDoc(doc(child, reference('retired'))));
    await assertFails(deleteDoc(doc(child, pending('parent', 'retired'))));
    const deletion = writeBatch(child);
    for (const path of [message('retired'), reference('retired'), ...copies('retired'), ...pendingFor('retired')]) {
      deletion.delete(doc(child, path));
    }
    await assertSucceeds(deletion.commit());
    const ttlDeletion = writeBatch(child);
    for (const path of [message('ttl-removed'), reference('ttl-removed'), ...copies('ttl-removed'), ...pendingFor('ttl-removed')]) {
      ttlDeletion.delete(doc(child, path));
    }
    await assertSucceeds(ttlDeletion.commit());
    const retiredIndex = db => query(collection(db, `${family}/chatInboxes/${retiredOwner}/chatMessageIndex`), limit(40));
    assert.deepEqual((await assertSucceeds(getDocs(retiredIndex(child)))).docs.map(row => row.id), ['group']);
    await assertFails(getDocs(retiredIndex(parent)));
    const retiredGroupCopies = copies('group').filter(path => path.includes(`/${retiredOwner}/`));
    const retainedGroupCopies = copies('group').filter(path => !retiredGroupCopies.includes(path));
    await assertFails(deleteDoc(doc(child, retainedGroupCopies[0])));
    const retiredInboxDeletion = writeBatch(child);
    for (const path of retiredGroupCopies) retiredInboxDeletion.delete(doc(child, path));
    await assertSucceeds(retiredInboxDeletion.commit());
    const retiredThreads = query(collection(child, `${family}/chatInboxes/${retiredOwner}/threads`), limit(30));
    assert.deepEqual((await assertSucceeds(getDocs(retiredThreads))).docs.map(row => row.id), ['family']);
    await assertFails(deleteDoc(doc(child, thread(childOwner))));
    await assertFails(deleteDoc(doc(child, thread(newOwner))));
    await assertSucceeds(deleteDoc(doc(child, thread(retiredOwner))));
    await assertSucceeds(deleteDoc(doc(child, job)));
    await environment.withSecurityRulesDisabled(async context => {
      const admin = context.firestore();
      for (const path of [message('retired'), reference('retired'), ...copies('retired'), ...pendingFor('retired'),
        reference('ttl-removed'), ...copies('ttl-removed'), ...pendingFor('ttl-removed')]) {
        assert.equal((await getDoc(doc(admin, path))).exists(), false);
      }
      for (const path of [...retiredGroupCopies, thread(retiredOwner)]) {
        assert.equal((await getDoc(doc(admin, path))).exists(), false);
      }
      for (const path of [message('current'), message('group'), thread(childOwner), thread(newOwner), ...retainedGroupCopies]) {
        assert.equal((await getDoc(doc(admin, path))).exists(), true);
      }
    });
  } finally {
    await environment.cleanup();
  }
});
