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
 * A caregiver leaves the family first, so the child's shared data stays with
 * the child. A child may delete the account only after every caregiver has
 * left (a child cannot remove a parent); the whole family is then deleted.
 */
function createAccountDeletion({store, auth, family, recursiveDelete}) {
  const read = async (tx, ref) => (await tx.get(ref)).data();

  async function deleteWhere(collection, field, value) {
    await store.runTransaction(async tx => {
      const rows = await tx.get(store.collection(collection).where(field, '==', value).limit(400));
      for (const row of rows.docs) tx.delete(row.ref);
    });
  }

  async function deleteInvites(field, value) {
    const ids = await store.runTransaction(async tx => {
      const rows = await tx.get(store.collection('pairingInvites').where(field, '==', value).limit(200));
      for (const row of rows.docs) {
        tx.delete(row.ref);
        tx.delete(store.doc(`familyInvitationStatus/${row.id}`));
      }
      return rows.docs.map(row => row.id);
    });
    for (const inviteId of ids) await deleteWhere('pairingCodeIndex', 'inviteId', inviteId);
  }

  async function deleteChildFamily(uid, familyId) {
    const memberUids = await store.runTransaction(async tx => {
      const data = await read(tx, store.doc(`families/${familyId}`));
      if (!data || data.childUid !== uid) fail('permission-denied');
      if ((data.managerUids ?? []).length > 0) {
        fail('failed-precondition', 'Caregivers must leave the family first');
      }
      return data.memberUids ?? [];
    });
    // Remaining non-manager members lose their membership with the family.
    for (const member of memberUids.filter(id => id !== uid)) {
      await store.runTransaction(async tx => {
        tx.delete(store.doc(familyMembershipPath(member)));
        tx.delete(store.doc(`familyAccounts/${member}`));
      });
    }
    await deleteInvites('familyId', familyId);
    await recursiveDelete(store.doc(`families/${familyId}`));
  }

  async function deleteAccount(uid, data) {
    exact(data ?? {}, []);
    const account = await store.runTransaction(async tx =>
      await read(tx, store.doc(familyMembershipPath(uid)))
        ?? await read(tx, store.doc(`familyAccounts/${uid}`)));
    if (account?.role === 'child') {
      await deleteChildFamily(uid, account.familyId);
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
