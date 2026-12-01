'use strict';
const fs = require('node:fs');
const test = require('node:test');
const {initializeTestEnvironment, assertSucceeds, assertFails} = require('@firebase/rules-unit-testing');
const {doc, setDoc, getDoc, deleteDoc, getDocs, collection, writeBatch} = require('firebase/firestore');

test('meal restore generations are private, source-bound on write, and sealed after commit', async () => {
  const env = await initializeTestEnvironment({
    projectId: `demo-child-restore-${process.pid}`,
    firestore: {host: '127.0.0.1', port: Number(process.env.FIRESTORE_EMULATOR_HOST?.split(':').at(-1) ?? 8087), rules: fs.readFileSync('firestore.rules', 'utf8')},
  });
  const claims = {email_verified: true, firebase: {sign_in_provider: 'google.com'}};
  const uid = 'restore-child';
  const familyId = 'restore-family';
  const path = `families/${familyId}/childMealRestores/${uid}/generations/first`;
  try {
    await env.withSecurityRulesDisabled(async context => {
      const db = context.firestore();
      await setDoc(doc(db, `users/${uid}/family/current`), {familyId, role: 'child'});
      await setDoc(doc(db, `families/${familyId}`), {childUid: uid, memberUids: [uid, 'restore-parent']});
      await setDoc(doc(db, `families/${familyId}/members/${uid}`), {role: 'child'});
      await setDoc(doc(db, `users/restore-parent/family/current`), {familyId, role: 'managingCaregiver'});
      await setDoc(doc(db, `families/${familyId}/members/restore-parent`), {role: 'managingCaregiver'});
      await setDoc(doc(db, `families/${familyId}/mirror/source`), {sourceId: 'active'});
    });

    const child = env.authenticatedContext(uid, claims).firestore();
    const parent = env.authenticatedContext('restore-parent', claims).firestore();
    const stranger = env.authenticatedContext('restore-stranger', claims).firestore();
    const row = {sourceId: 'active', table: 'meal', row: {id: 1}};
    const manifest = {sourceId: 'active', generationId: 'first', formatVersion: 1,
      schemaVersion: 53, digest: 'a'.repeat(64), rowCounts: {meal: 1}, omittedLocalWizardLinks: 0};
    const rowPath = `${path}/rows/meal_0`;
    await assertSucceeds(getDoc(doc(child, `users/${uid}/family/current`)));
    await assertFails(getDoc(doc(parent, `users/${uid}/family/current`)));
    await assertSucceeds(getDoc(doc(parent, 'users/restore-parent/family/current')));
    await assertFails(setDoc(doc(child, rowPath), {...row, sourceId: 'stale'}));
    await assertSucceeds(setDoc(doc(child, rowPath), row));
    await assertFails(getDoc(doc(child, rowPath)));
    await assertFails(setDoc(doc(parent, path), manifest));
    await assertSucceeds(setDoc(doc(child, path), manifest));
    await assertSucceeds(getDoc(doc(child, rowPath)));
    await assertSucceeds(getDocs(collection(child, `${path}/rows`)));
    await assertFails(getDoc(doc(parent, path)));
    await assertFails(getDocs(collection(parent, `${path}/rows`)));
    await assertFails(getDoc(doc(stranger, rowPath)));
    await assertSucceeds(setDoc(doc(child, rowPath), row));
    await assertSucceeds(setDoc(doc(child, path), manifest));
    await assertFails(setDoc(doc(child, rowPath), {...row, row: {id: 2}}));
    await assertFails(setDoc(doc(child, `${path}/rows/meal_1`), row));
    await assertFails(deleteDoc(doc(child, path)));
    await env.withSecurityRulesDisabled(async context => {
      const db = context.firestore();
      const batch = writeBatch(db);
      batch.delete(doc(db, `families/${familyId}/members/${uid}`));
      batch.delete(doc(db, `users/${uid}/family/current`));
      await batch.commit();
    });
    await assertFails(getDoc(doc(child, rowPath)));
    const binding = await assertSucceeds(getDoc(doc(child, `users/${uid}/family/current`)));
    if (binding.exists()) throw new Error('Disconnected child still has a family binding');
  } finally {
    await env.cleanup();
  }
});
