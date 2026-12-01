---
name: firebase-local-testing
description: Run all local Firestore and Firebase Functions checks for diabeatthis, including SDK reads, writes, listeners, transactions, security rules, and Android integration. Use for any Firestore feature and local emulator startup or troubleshooting.
---

# Local Firebase testing

Run commands individually. Use the current worktree's `backend/family`. Delegate test execution to Luna when requested and wait for its result. Keep the emulator serving Android separate from rule-test fixtures.

## Backend tests without emulators

Run the relevant existing test file directly. For example:

```bash
node test/pairing_code.test.cjs
```

```bash
node test/family_service.test.cjs
```

## Firestore rules

Use the isolated emulator on `127.0.0.1:8191`. Its root response only confirms a listener. The test runner must successfully load the worktree rules and reach assertions. Never point a suite that resets fixtures at the Android emulator on port 8087.

If the root responds but `loadFirestoreRules` reports `fetch failed`, check loopback from the same Node runtime as the test runner. Print the underlying error code to distinguish a connection failure from a response from the emulator:

```bash
mise exec node@22 -- node -e 'fetch("http://127.0.0.1:8191/", {signal: AbortSignal.timeout(3000)}).then(r => { console.log(r.status); if (!r.ok) process.exitCode = 1; }).catch(e => { console.error(e.cause?.code ?? e.name); process.exitCode = 1; })'
```

```bash
env FIRESTORE_EMULATOR_HOST=127.0.0.1:8191 mise exec node@22 -- node --test test/rules/typed_mirror_cutover.test.cjs
```

Use the installed `local-firestore-rules` skill for refreshing the Android emulator rules while retaining documents.

## Firestore SDK feature checks

- Use this skill for every Firestore feature in the migration, including changes that use only the SDK. Start with `rg --files test backend/family/test` from the worktree root to locate existing suites. Read the migration plan for expected behavior and outstanding verification.
- Identify the repository or provider, collection paths, expected document changes, caller role, and relevant family scope. Reuse its existing tests and fixtures.
- Check reads, missing documents, filters, ordering and pagination using the application's ordinary client role. Check listeners after a create, update and delete. Verify reconnect or resubscription when the feature depends on it.
- Test authorized writes and the expected denials for other roles or families. For batches and transactions, verify the entire committed state and rollback on rejection. For queued writes, verify retry and the final server state.
- Keep synthetic fixture writes and deletes within the test scope. Use `verify-read` for direct storage checkpoints. An administrative read verifies storage only. Keep the emulator serving Android available for app-level checks.
- Run each existing suite as a separate command. For suites using the Node test runner, use `node --test <test-file>`. For Flutter suites, use `flutter test --no-pub <test-file>`.

For a full migration run, cover all of these paths:

| Area | Verify against local Firebase |
| --- | --- |
| Membership and pairing | Invitation and role changes, read permissions for family members and outsiders, removal of membership and private data on detach |
| Mirror | Initial export, ongoing child changes, caregiver writes with `id: null` and the child's acknowledgement on the same document, pause and resume, deletion cascades |
| Shared app data | Meals and plans, ingredient catalog, activity definitions and schedules, upcoming occurrences, history and dashboard reads for both roles |
| Chat | Family and private conversations, listeners, offline retry, unread flags, receipts, retention changes and private-thread cleanup |
| Family requests | Treatment and meal decision creation, claim and handover, responses, expiry, linked family-chat cards, and resulting meal updates |
| Notifications | Dispatch payload and routing, badge updates, opening the corresponding conversation or request, and watch presentation where applicable |

Record Flutter fixture results, Firestore rules assertions, and Android SDK results separately for every area. For two-device checks use the `firebase-android-cutover` skill in `tool/testing/skills`. An emulator-side dispatch assertion does not verify delivery to a device.

## Android pairing and callables

Check localhost ports separately: Functions 5101, Firestore 8087, Auth 9099. Use the installed `local-firebase-functions` skill for startup and verification. With Auth and Firestore already up, start Functions alone:

```bash
env FIRESTORE_EMULATOR_HOST=127.0.0.1:8087 FIREBASE_AUTH_EMULATOR_HOST=127.0.0.1:9099 firebase emulators:start --only functions --project demo-diabeatthis-family
```

When all three demo services are stopped and their ports are free, start them in one session with JDK 21. The shared session connects Functions to Auth and Firestore and loads the Firestore triggers:

```bash
mise exec java@temurin-21 -- firebase emulators:start --only auth,firestore,functions --project demo-diabeatthis-family
```

Run from `backend/family`. Keep the session handle and wait for `All emulators ready`. Check the expected ports and confirm which callables and Firestore triggers initialized before retrying on Android. Use synthetic accounts and the local app build. For a database checkpoint, use `verify-read` and distinguish a privileged storage check from a read made by the app's account.

## Permissions and results

Reuse available approvals. When the user requests no prompts and a command requires escalation, leave that command unrun and continue independent checks. A skill cannot grant runtime permissions. Report emulator startup, test assertions, and Android behavior separately. An interrupted or unavailable emulator test has no assertion result.
