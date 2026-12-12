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
        for (const slot of slots.docs) tx.delete(slot.ref);
        tx.delete(store.doc(familyMembershipPath(member)));
        tx.delete(store.doc(`familyAccounts/${member}`));
      });
    }
    await deleteInvites('familyId', familyId);
    await recursiveDelete(store.doc(`families/${familyId}`));
  }

  async function deleteAccount(uid, options = {}) {
    exact(options, ['deleteFamilyWithCaregivers']);
    const account = await store.runTransaction(async tx =>
      await read(tx, store.doc(familyMembershipPath(uid)))
        ?? await read(tx, store.doc(`familyAccounts/${uid}`)));
    if (account?.role === 'child') {
      await deleteChildFamily(uid, account.familyId, options.deleteFamilyWithCaregivers === true);
    } else if (account?.familyId) {
      await family.disconnect(uid, {memberId: 'self'});
      await recursiveDelete(store.doc(`families/${account.familyId}/chatRetentionQueue/${uid}`));
    }
    // Invitations this user asked to join keep their Google profile; remove them.
    await deleteInvites('candidateUid', uid);
    for (const collection of USER_DOCUMENTS) {
      await recursiveDelete(store.doc(`${collection}/${uid}`));
    }
    try {
      await auth.deleteUser(uid);
    } catch (error) {
      if (error?.code !== 'auth/user-not-found') throw error;
    }
    return {deleted: true};
  }

  return {deleteAccount};
}

module.exports = {createAccountDeletion, USER_DOCUMENTS};
