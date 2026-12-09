'use strict';

// E2E fixture only. This is privileged test setup, not a callable or a
// substitute for testing pairing through the app.
const {randomBytes} = require('node:crypto');

const projectId = 'demo-diabeatthis-family';
function requireLocalEnvironment(env) {
  if (env.FIRESTORE_EMULATOR_HOST !== '127.0.0.1:8087' ||
      env.FIREBASE_AUTH_EMULATOR_HOST !== '127.0.0.1:9099' ||
      [env.GCLOUD_PROJECT, env.GOOGLE_CLOUD_PROJECT].some(
        value => value && value !== projectId)) {
    throw new Error('Refusing non-local Firebase fixture environment');
  }
}
function syntheticEmail(email) {
  return typeof email === 'string' &&
    /^[a-z0-9._%+-]+@(?:example\.(?:com|org|net|test|invalid)|[a-z0-9.-]+\.(?:test|invalid|local))$/i.test(email);
}

async function main() {
  requireLocalEnvironment(process.env);
  const [childEmail, caregiverEmail, ...extra] = process.argv.slice(2);
  if (extra.length || !syntheticEmail(childEmail) ||
      !syntheticEmail(caregiverEmail) ||
      childEmail.toLowerCase() === caregiverEmail.toLowerCase()) {
    throw new Error('Provide two distinct synthetic Auth Emulator email addresses');
  }

  // Imports and SDK initialization only after the fixed-host checks.
  const {initializeApp, deleteApp} = require('firebase-admin/app');
  const {getAuth} = require('firebase-admin/auth');
  const {getFirestore} = require('firebase-admin/firestore');
  const {createFamilyService} = require('../../common/family_service.cjs');
  const {profile} = require('../../common/security.cjs');
  const {familyMembershipPath} = require('../../common/family_membership_path.cjs');

  const app = initializeApp({projectId});
  let store;
  try {
    const auth = getAuth(app);
    store = getFirestore(app);
    const [child, caregiver] = await Promise.all([
      auth.getUserByEmail(childEmail),
      auth.getUserByEmail(caregiverEmail),
    ]);
    // Validate the actual enrolled profiles, without manufacturing credentials.
    for (const user of [child, caregiver]) {
      profile(user);
      if (!syntheticEmail(user.email) ||
          !user.providerData.some(p => p.providerId === 'google.com' &&
            syntheticEmail(p.email ?? user.email))) {
        throw new Error('Refusing non-synthetic or unverified Google account');
      }
      const paths = [familyMembershipPath(user.uid), 'familyAccounts/' + user.uid];
      const docs = await Promise.all(paths.map(path => store.doc(path).get()));
      if (docs.some(doc => doc.exists)) {
        throw new Error('Refusing to change existing test membership');
      }
    }

    // This random key is scoped to this fixture process; never load cloud secrets.
    process.env.PAIRING_HMAC_KEY = randomBytes(32).toString('hex');
    const service = createFamilyService({store, auth});
    const invite = await service.createInvite(child.uid, {});
    await service.requestJoin(caregiver.uid, {inviteId: invite.id, token: invite.token});
    await service.decide(child.uid, {inviteId: invite.id, approve: true});

    const [childDoc, caregiverDoc] = await Promise.all([
      store.doc(familyMembershipPath(child.uid)).get(),
      store.doc(familyMembershipPath(caregiver.uid)).get(),
    ]);
    const c = childDoc.data(), p = caregiverDoc.data();
    if (!c?.familyId || c.familyId !== p?.familyId || c.role !== 'child' ||
        p.role !== 'managingCaregiver') {
      throw new Error('Fixture roster verification failed');
    }
    const family = store.doc('families/' + c.familyId);
    const [familyDoc, sourceDoc] = await Promise.all([
      family.get(), family.collection('mirror').doc('source').get(),
    ]);
    const data = familyDoc.data();
    if (sourceDoc.exists || data?.memberUids?.length !== 2 ||
        data.childUid !== child.uid || !data.managerUids?.includes(caregiver.uid)) {
      throw new Error('Fixture source or roster verification failed');
    }
    console.log(JSON.stringify({fixture: true, projectId, members: 2,
      childRole: true, caregiverRole: true, sourceExists: false}));
  } finally {
    if (store) await store.terminate();
    await deleteApp(app);
  }
}

module.exports = {requireLocalEnvironment, syntheticEmail};
if (require.main === module) {
  main().catch(() => {
    // Do not print credentials, IDs, invitation secrets, or raw SDK errors.
    console.error('Local family fixture refused or failed; inspect test setup.');
    process.exitCode = 1;
  });
}
