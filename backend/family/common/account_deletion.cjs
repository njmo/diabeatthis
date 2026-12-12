'use strict';
const {FamilyError, exact, hash} = require('./security.cjs');
const {familyMembershipPath} = require('./family_membership_path.cjs');
const {chatMemberProfile, stageRetiredCaregiverChat} = require('./chat_member_profile.cjs');

const fail = (code, message) => { throw new FamilyError(code, message); };
const ID_TOKEN_GRACE_MS = 2 * 60 * 60 * 1000;

// Top-level documents keyed by the user's UID. Subcollections are removed too.
const USER_DOCUMENTS = [
  'users', 'soloMirrors', 'familyAccounts', 'familyChatAccounts', 'familyChatServerTime',
  'familyChatSettingsViews', 'familyJoinRequests', 'familyMealDecisionPreferences',
  'familyMealDecisionSignals', 'familyMirrorSignals', 'familyPlanSignals', 'familyPushDevices',
];

/**
 * Erases a user's cloud data and Firebase Auth account (GDPR art. 17).
 *
 * Run by the administrator on a verified request (tools/delete_account.cjs).
 * A caregiver leaves the family first, so the child's shared data stays with
 * the child. Deleting a child deletes the whole family; while caregivers are
 * still linked this needs deleteFamilyWithCaregivers, used when a parent or
 * legal guardian asks for the child's data to be erased.
 */
function createAccountDeletion({store, auth, family, recursiveDelete}) {
  const read = async (tx, ref) => (await tx.get(ref)).data();

  async function deleteInvites(field, value) {
    for (;;) {
      const count = await store.runTransaction(async tx => {
        const rows = await tx.get(store.collection('pairingInvites').where(field, '==', value).limit(100));
        const indexes = await Promise.all(rows.docs.map(row => tx.get(
          store.collection('pairingCodeIndex').where('inviteId', '==', row.id).limit(2),
        )));
        for (const [i, row] of rows.docs.entries()) {
          for (const index of indexes[i].docs) tx.delete(index.ref);
          // Keep the invitation as a cursor until every index has been removed.
          if (indexes[i].docs.length === 2) continue;
          tx.delete(row.ref);
          tx.delete(store.doc(`familyInvitationStatus/${row.id}`));
          // A pending approval copies the applicant's Google profile.
          const familyId = row.data()?.familyId;
          if (typeof familyId === 'string' && familyId) {
            tx.delete(store.doc(`families/${familyId}/joinApprovals/${row.id}`));
          }
        }
        return rows.docs.length;
      });
      if (count === 0) return;
    }
  }

  // Membership only points to the current family. Scan request metadata by
  // document name to include former families and epoch-qualified eligibility.
  async function eraseFamilyRequestReferences(uid) {
    const requests = store.collectionGroup('requests').orderBy('__name__')
      .select('senderUid', 'recipientUid', 'claimedByUid',
        'eligibleCaregiverKeys', 'handoverFromUid', 'decisionPresence.uid')
      .limit(200);
    const caregiverUid = key => key.slice(0, key.lastIndexOf(':'));
    let cursor = null;
    for (;;) {
      const next = await store.runTransaction(async tx => {
        const {docs} = await tx.get(cursor ? requests.startAfter(cursor) : requests);
        const removals = [];
        const updates = [];
        for (const row of docs) {
          if (!/^families\/[^/]+\/requests\/[^/]+$/.test(row.ref.path)) continue;
          const data = row.data();
          const keys = Array.isArray(data.eligibleCaregiverKeys) ? data.eligibleCaregiverKeys : null;
          const remaining = keys?.filter(key => caregiverUid(key) !== uid);
          const recipientRemoved = data.recipientUid === uid;
          if (data.senderUid === uid || data.claimedByUid === uid ||
              (recipientRemoved && !remaining?.length)) {
            removals.push(row.ref);
          } else if (recipientRemoved || remaining?.length !== keys?.length ||
                     data.handoverFromUid === uid || data.decisionPresence?.uid === uid) {
            const current = await read(tx, row.ref);
            if (recipientRemoved) {
              const nextKey = remaining.find(key => caregiverUid(key) === data.claimedByUid)
                ?? remaining[0];
              current.recipientUid = caregiverUid(nextKey);
              current.recipientEpoch = nextKey.slice(nextKey.lastIndexOf(':') + 1);
            }
            if (remaining) current.eligibleCaregiverKeys = remaining;
            if (current.handoverFromUid === uid) delete current.handoverFromUid;
            if (current.decisionPresence?.uid === uid) delete current.decisionPresence;
            updates.push([row.ref, current]);
          }
        }
        for (const ref of removals) tx.delete(ref);
        for (const [ref, data] of updates) tx.set(ref, data);
        return docs.at(-1)?.ref ?? null;
      });
      if (!next) return;
      cursor = next;
    }
  }

  async function deleteChildFamily(uid, familyId, deleteFamilyWithCaregivers) {
    const memberUids = await store.runTransaction(async tx => {
      const data = await read(tx, store.doc(`families/${familyId}`));
      // Already deleted by an interrupted earlier run: finish the rest.
      if (!data) return [];
      if (data.childUid !== uid) fail('permission-denied');
      if ((data.managerUids ?? []).length > 0 && !deleteFamilyWithCaregivers) {
        fail('failed-precondition', 'Caregivers are still linked to the family');
      }
      return data.memberUids ?? [];
    });
    // Other members lose their membership and this family's notification slots.
    for (const member of memberUids.filter(id => id !== uid)) {
      await store.runTransaction(async tx => {
        const slots = await tx.get(store.collection(`familyPushDevices/${member}/slots`)
          .where('familyId', '==', familyId).limit(100));
        const membership = store.doc(familyMembershipPath(member));
        const legacy = store.doc(`familyAccounts/${member}`);
        // On a retry the member may already belong to another family: keep that.
        const current = (await tx.get(membership)).data();
        const currentLegacy = (await tx.get(legacy)).data();
        for (const slot of slots.docs) tx.delete(slot.ref);
        if (current?.familyId === familyId) tx.delete(membership);
        if (currentLegacy?.familyId === familyId) tx.delete(legacy);
      });
    }
    await deleteInvites('familyId', familyId);
    const ref = store.doc(`families/${familyId}`);
    // Family rules require this root to admit writes. Remove it before the
    // subtree sweep, including on an account whose last ID token is still valid.
    await store.runTransaction(async tx => {
      const current = await read(tx, ref);
      if (current && current.childUid !== uid) fail('permission-denied');
      tx.delete(ref);
    });
    await recursiveDelete(ref);
  }

  // An older client wrote only familyAccounts; family.disconnect needs the
  // modern membership, so remove the caregiver from the family directly.
  async function removeLegacyCaregiver(uid, familyId) {
    await store.runTransaction(async tx => {
      const ref = store.doc(`families/${familyId}`);
      const data = await read(tx, ref);
      const memberRef = ref.collection('members').doc(uid);
      const member = await read(tx, memberRef);
      const profile = await read(tx, ref.collection('chatProfiles').doc(uid));
      const legacy = store.doc(`familyAccounts/${uid}`);
      const binding = await read(tx, legacy);
      if (data && data.childUid !== uid) {
        tx.update(ref, {
          memberUids: (data.memberUids ?? []).filter(id => id !== uid),
          managerUids: (data.managerUids ?? []).filter(id => id !== uid),
        });
      }
      stageRetiredCaregiverChat(store, tx, familyId, uid,
        profile?.epoch ?? (member && chatMemberProfile(member).epoch));
      tx.delete(memberRef);
      if (binding?.familyId === familyId) tx.delete(legacy);
    });
  }

  async function ignoreMissingUser(action) {
    try {
      await action();
    } catch (error) {
      if (error?.code !== 'auth/user-not-found') throw error;
    }
  }

  async function deleteAccount(uid, options = {}) {
    exact(options, ['deleteFamilyWithCaregivers']);
    const readAccount = () => store.runTransaction(async tx =>
      await read(tx, store.doc(familyMembershipPath(uid)))
        ?? await read(tx, store.doc(`familyAccounts/${uid}`)));
    // Refuse before touching the sign-in, so a refused request leaves the
    // account working.
    const before = await readAccount();
    if (before?.role === 'child' && options.deleteFamilyWithCaregivers !== true) {
      const familyDoc = await store.runTransaction(tx =>
        read(tx, store.doc(`families/${before.familyId}`)));
      if ((familyDoc?.managerUids ?? []).length > 0) {
        fail('failed-precondition', 'Caregivers are still linked to the family');
      }
    }
    // Older ID tokens can still be valid. Install the Firestore write fence
    // before sweeping, and leave it active if the deletion is interrupted.
    const fence = store.doc(`accountDeletionFences/${hash(uid)}`);
    const originalMembership = await store.runTransaction(async tx => {
      const saved = await read(tx, fence);
      const membership = before?.familyId
        ? {familyId: before.familyId, role: before.role}
        : saved?.membership;
      tx.set(fence, {deleteAfter: null, ...(membership ? {membership} : {})});
      return membership;
    });
    if (auth.updateUser) await ignoreMissingUser(() => auth.updateUser(uid, {disabled: true}));
    if (auth.revokeRefreshTokens) await ignoreMissingUser(() => auth.revokeRefreshTokens(uid));
    const currentAccount = await readAccount();
    const account = currentAccount ?? originalMembership;
    if (account?.role === 'child') {
      await deleteChildFamily(uid, account.familyId, options.deleteFamilyWithCaregivers === true);
    } else if (account?.familyId) {
      // Revoke family access before deleting the caregiver's data. The fence
      // retains the family ID so the remaining cleanup can be retried.
      if (currentAccount) {
        const modern = await store.runTransaction(tx => read(tx, store.doc(familyMembershipPath(uid))));
        if (modern?.familyId) {
          await family.disconnect(uid, {memberId: 'self'});
        } else {
          await removeLegacyCaregiver(uid, account.familyId);
        }
      }
      await recursiveDelete(store.doc(`families/${account.familyId}/chatRetentionQueue/${uid}`));
    }
    await eraseFamilyRequestReferences(uid);
    // Invitations this user asked to join keep their Google profile; remove them.
    await deleteInvites('candidateUid', uid);
    for (const collection of USER_DOCUMENTS) {
      await recursiveDelete(store.doc(`${collection}/${uid}`));
    }
    await ignoreMissingUser(() => auth.deleteUser(uid));
    await store.runTransaction(async tx => {
      tx.set(fence, {deleteAfter: new Date(Date.now() + ID_TOKEN_GRACE_MS)});
    });
    return {deleted: true};
  }

  return {deleteAccount};
}

module.exports = {createAccountDeletion, USER_DOCUMENTS};
