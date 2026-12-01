'use strict';

const test = require('node:test');
const {readFileSync} = require('node:fs');
const {resolve} = require('node:path');
const {assertFails, assertSucceeds, initializeTestEnvironment} = require('@firebase/rules-unit-testing');
const {collection, doc, getDoc, getDocs, limit, query, setDoc} = require('firebase/firestore');

test('standalone catalog readers can get public products and only the active release', async () => {
  const environment = await initializeTestEnvironment({
    projectId: 'demo-diabeatthis-catalog-sdk',
    firestore: {rules: readFileSync(resolve(__dirname, '../../firestore.rules'), 'utf8')},
  });
  const pointer = 'common/ingredient_search';
  const active = `${pointer}/releases/release-current`;
  const old = `${pointer}/releases/release-old`;
  const item = 'common/ingredients/items/usda_1';
  try {
    await environment.withSecurityRulesDisabled(async context => {
      const db = context.firestore();
      await Promise.all([
        setDoc(doc(db, pointer), {activeRelease: 'release-current'}),
        setDoc(doc(db, active), {schemaVersion: 1}),
        setDoc(doc(db, `${active}/chunks/1`), {entries: []}),
        setDoc(doc(db, old), {schemaVersion: 1}),
        setDoc(doc(db, `${old}/chunks/1`), {entries: []}),
        setDoc(doc(db, item), {name: 'Apple'}),
        setDoc(doc(db, `${item}/translations/pl`), {name: 'Jabłko'}),
      ]);
    });
    const db = environment.unauthenticatedContext().firestore();
    await assertSucceeds(getDoc(doc(db, pointer)));
    await assertSucceeds(getDoc(doc(db, active)));
    await assertSucceeds(getDocs(query(collection(db, `${active}/chunks`), limit(100))));
    await assertSucceeds(getDoc(doc(db, item)));
    await assertSucceeds(getDoc(doc(db, `${item}/translations/pl`)));
    await assertFails(getDoc(doc(db, old)));
    await assertFails(getDocs(query(collection(db, `${old}/chunks`), limit(100))));
    await assertFails(getDocs(query(collection(db, `${active}/chunks`), limit(101))));
    await assertFails(getDocs(collection(db, 'common/ingredients/items')));
    await assertFails(getDoc(doc(db, `${item}/translations/de`)));
    await assertFails(setDoc(doc(db, pointer), {activeRelease: 'release-old'}));
  } finally {
    await environment.cleanup();
  }
});
