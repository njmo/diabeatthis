'use strict';

// Erases a user's cloud data and Firebase Auth account after a deletion
// request sent to kontakt@diabeatthis.app from the account's address.
//
//   node tools/delete_account.cjs PROJECT_ID EMAIL            # show what happens
//   node tools/delete_account.cjs PROJECT_ID UID --apply      # e.g. rerun after the Auth account is gone
//   node tools/delete_account.cjs PROJECT_ID EMAIL --apply
//   node tools/delete_account.cjs PROJECT_ID EMAIL --apply --delete-family-with-caregivers
//
// A child account with linked caregivers is refused unless a parent or legal
// guardian asked for the child's data to be erased; then pass the last flag.
const {initializeApp} = require('firebase-admin/app');
const {getAuth} = require('firebase-admin/auth');
const {getFirestore} = require('firebase-admin/firestore');
const {createFamilyService} = require('../common/family_service.cjs');
const {createAccountDeletion} = require('../common/account_deletion.cjs');
const {familyMembershipPath} = require('../common/family_membership_path.cjs');

async function main() {
  const [projectId, account, ...flags] = process.argv.slice(2);
  const unknown = flags.filter(flag => !['--apply', '--delete-family-with-caregivers'].includes(flag));
  if (!projectId || !account || unknown.length > 0) {
    throw new Error('Usage: node tools/delete_account.cjs PROJECT_ID EMAIL|UID [--apply] [--delete-family-with-caregivers]');
  }
  const app = initializeApp({projectId});
  const store = getFirestore(app);
  const auth = getAuth(app);
  // An interrupted run may already have removed the Auth account; the UID still works.
  const user = account.includes('@')
    ? await auth.getUserByEmail(account)
    : {uid: account};
  // Same lookup as the deletion itself: modern membership, then the legacy one.
  const membership = (await store.doc(familyMembershipPath(user.uid)).get()).data()
    ?? (await store.doc(`familyAccounts/${user.uid}`).get()).data();
  const family = membership?.familyId
    ? (await store.doc(`families/${membership.familyId}`).get()).data() : null;
  console.log(`Account: ${user.uid}`);
  console.log(`Role: ${membership?.role ?? 'no family'}`);
  if (family) {
    console.log(`Family: ${membership.familyId}, members: ${family.memberUids?.length ?? 0}, caregivers: ${family.managerUids?.length ?? 0}`);
    console.log(membership.role === 'child'
      ? 'The whole family and its shared data will be deleted.'
      : 'The account leaves the family; the child\'s data stays.');
  }
  if (!flags.includes('--apply')) {
    console.log('Dry run. Add --apply to delete.');
    return;
  }
  const deletion = createAccountDeletion({
    store, auth, family: createFamilyService({store, auth}),
    recursiveDelete: ref => store.recursiveDelete(ref),
  });
  await deletion.deleteAccount(user.uid, {
    deleteFamilyWithCaregivers: flags.includes('--delete-family-with-caregivers'),
  });
  console.log('Deleted. Save the UID above in case a rerun is needed.');
}

main().catch(error => {
  console.error(error);
  process.exitCode = 1;
});
