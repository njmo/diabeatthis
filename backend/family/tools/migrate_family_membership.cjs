'use strict';

const {deleteApp, initializeApp} = require('firebase-admin/app');
const {getFirestore} = require('firebase-admin/firestore');
const {familyMembershipPath} = require('../common/family_membership_path.cjs');
const {chatMemberProfile} = require('../common/chat_member_profile.cjs');

async function* legacyMemberships(store, uids) {
  const collection = store.collection('familyAccounts');
  if (uids == null) {
    yield* collection.stream();
    return;
  }
  for (const uid of new Set(uids)) {
    yield await collection.doc(uid).get();
  }
}

async function migrateFamilyMembership(store, {apply = false, uids} = {}) {
  const counts = {scanned: 0, pending: 0, copied: 0, current: 0, unbound: 0, invalid: 0, conflicts: 0, profilesPending: 0, profilesCreated: 0};
  for await (const legacy of legacyMemberships(store, uids)) {
    counts.scanned++;
    const uid = legacy.id;
    const result = await store.runTransaction(async tx => {
      const membership = (await tx.get(legacy.ref)).data();
      if (membership == null) return {state: 'unbound'};
      const {familyId, role} = membership;
      if (typeof familyId !== 'string' || familyId.length === 0 || familyId.includes('/') ||
          !['child', 'managingCaregiver'].includes(role)) return {state: 'invalid'};

      const familyRef = store.doc(`families/${familyId}`);
      const currentRef = store.doc(familyMembershipPath(uid));
      const profileRef = familyRef.collection('chatProfiles').doc(uid);
      const [familySnap, memberSnap, currentSnap, profileSnap] = await tx.getAll(
        familyRef, familyRef.collection('members').doc(uid), currentRef,
        profileRef,
      );
      const family = familySnap.data();
      const member = memberSnap.data();
      if (member?.role !== role || !Array.isArray(family?.memberUids) || !family.memberUids.includes(uid) ||
          (role === 'child' ? family.childUid !== uid : !Array.isArray(family.managerUids) || !family.managerUids.includes(uid))) {
        return {state: 'invalid'};
      }

      if (currentSnap.exists) {
        const current = currentSnap.data();
        if (current.familyId !== familyId || current.role !== role) return {state: 'conflicts'};
      }
      const profileMissing = !profileSnap.exists;
      if (apply && profileMissing) {
        const preferences = (await tx.get(store.doc(`familyChatAccounts/${uid}`))).data();
        tx.create(profileRef, chatMemberProfile(member, preferences?.enabled));
      }
      if (apply && !currentSnap.exists) tx.create(currentRef, {familyId, role});
      return {
        state: currentSnap.exists ? 'current' : apply ? 'copied' : 'pending',
        profileMissing,
      };
    });
    counts[result.state]++;
    if (result.profileMissing) counts[apply ? 'profilesCreated' : 'profilesPending']++;
  }
  return counts;
}

async function main() {
  const [projectId, mode, ...rest] = process.argv.slice(2);
  if (!projectId || !['--dry-run', '--apply'].includes(mode) || rest.length > 0) {
    throw new Error('Usage: node tools/migrate_family_membership.cjs PROJECT_ID --dry-run|--apply');
  }
  const app = initializeApp({projectId});
  try {
    const counts = await migrateFamilyMembership(getFirestore(app), {apply: mode === '--apply'});
    console.log(JSON.stringify({projectId, mode, ...counts}));
    if (counts.invalid || counts.conflicts) process.exitCode = 2;
  } finally {
    await deleteApp(app);
  }
}

if (require.main === module) {
  main().catch(error => {
    console.error(error.message);
    process.exitCode = 1;
  });
}

module.exports = {migrateFamilyMembership};
