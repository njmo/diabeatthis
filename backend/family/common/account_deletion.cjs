'use strict';
const {FamilyError, exact} = require('./security.cjs');
const {familyMembershipPath} = require('./family_membership_path.cjs');

const fail = (code, message) => { throw new FamilyError(code, message); };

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

  // Deletes in pages until nothing matches, so no personal data is left behind.
  async function deleteWhere(collection, field, value) {
    for (;;) {
      const count = await store.runTransaction(async tx => {
        const rows = await tx.get(store.collection(collection).where(field, '==', value).limit(400));
        for (const row of rows.docs) tx.delete(row.ref);
        return rows.docs.length;
      });
      if (count === 0) return;
    }
  }

  async function deleteInvites(field, value) {
    for (;;) {
      const ids = await store.runTransaction(async tx => {
        const rows = await tx.get(store.collection('pairingInvites').where(field, '==', value).limit(200));
        for (const row of rows.docs) {
          tx.delete(row.ref);
          tx.delete(store.doc(`familyInvitationStatus/${row.id}`));
          // A pending approval copies the applicant's Google profile.
          const familyId = row.data()?.familyId;
          if (typeof familyId === 'string' && familyId) {
            tx.delete(store.doc(`families/${familyId}/joinApprovals/${row.id}`));
          }
        }
        return rows.docs.map(row => row.id);
      });
      if (ids.length === 0) return;
      for (const inviteId of ids) await deleteWhere('pairingCodeIndex', 'inviteId', inviteId);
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
    await recursiveDelete(store.doc(`families/${familyId}`));
  }

  // An older client wrote only familyAccounts; family.disconnect needs the
  // modern membership, so remove the caregiver from the family directly.
  async function removeLegacyCaregiver(uid, familyId) {
    await store.runTransaction(async tx => {
      const ref = store.doc(`families/${familyId}`);
      const data = await read(tx, ref);
      if (data && data.childUid !== uid) {
        tx.update(ref, {
          memberUids: (data.memberUids ?? []).filter(id => id !== uid),
          managerUids: (data.managerUids ?? []).filter(id => id !== uid),
        });
      }
      tx.delete(store.doc(`families/${familyId}/members/${uid}`));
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
    // Stop new sign-ins and token refreshes first, so the app cannot recreate
    // data during the sweep. An ID token already issued lasts at most an hour.
    if (auth.updateUser) await ignoreMissingUser(() => auth.updateUser(uid, {disabled: true}));
    if (auth.revokeRefreshTokens) await ignoreMissingUser(() => auth.revokeRefreshTokens(uid));
    const account = await store.runTransaction(async tx =>
      await read(tx, store.doc(familyMembershipPath(uid)))
        ?? await read(tx, store.doc(`familyAccounts/${uid}`)));
    if (account?.role === 'child') {
      await deleteChildFamily(uid, account.familyId, options.deleteFamilyWithCaregivers === true);
    } else if (account?.familyId) {
      // Before leaving: afterwards the membership that locates it is gone.
      await recursiveDelete(store.doc(`families/${account.familyId}/chatRetentionQueue/${uid}`));
      const modern = await store.runTransaction(tx => read(tx, store.doc(familyMembershipPath(uid))));
      if (modern?.familyId) {
        await family.disconnect(uid, {memberId: 'self'});
      } else {
        await removeLegacyCaregiver(uid, account.familyId);
      }
    }
    // Invitations this user asked to join keep their Google profile; remove them.
    await deleteInvites('candidateUid', uid);
    for (const collection of USER_DOCUMENTS) {
      await recursiveDelete(store.doc(`${collection}/${uid}`));
    }
    await ignoreMissingUser(() => auth.deleteUser(uid));
    return {deleted: true};
  }

  return {deleteAccount};
}

module.exports = {createAccountDeletion, USER_DOCUMENTS};
