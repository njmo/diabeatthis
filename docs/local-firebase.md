# Local Firebase (Android development)

This opt-in mode uses the Firebase Auth and Firestore SDKs against the Emulator
Suite with synthetic accounts only. It does not change the usual cloud build,
Firestore rules or production credentials. The separate Android package
`pl.diabeatthis.app.local` has its own app storage and demo Firebase project.

Start the backend from `backend/family`:

```sh
npx firebase emulators:start --only auth,firestore --project demo-diabeatthis-family
```

From the Flutter project root, on an Android emulator:

```sh
DIABEATTHIS_LOCAL_FIREBASE=1 flutter run --debug --flavor localFirebase \
  --dart-define=LOCAL_FAMILY_FIREBASE=true \
  --dart-define=FAMILY_MIRROR_CUTOVER_PROJECT=demo-diabeatthis-family \
  --dart-define=FAMILY_MIRROR_PUBLISHER_EPOCH=0123456789abcdef0123456789abcdef \
  -d emulator-5554
```

Auth connects to 10.0.2.2:9099 and Firestore to 10.0.2.2:8087.
Both build switches are required. Use only synthetic emulator accounts, never
cloud credentials. Local builds cannot create release variants.

Scope: SDK endpoint configuration and explicit debug-only typed mirror
transport. The production typed mirror cutover predicate remains unchanged.
The debug build accepts only the named demo project and exact local Firestore
endpoint. Cloud Functions and push notifications are not supported in this
mode; ordinary pairing remains blocked until a separately reviewed local
integration exists. The interactive Auth Emulator Google sign-in page has
been reached on Android; use synthetic accounts only.

## Local Android E2E family fixture

The real pairing callable is deliberately unavailable in this debug mode.
To prepare a family for **subsequent SDK mirror tests**, sign in with two
distinct synthetic Google accounts in Auth Emulator, then use the privileged
test fixture from `backend/family`:

```sh
FIRESTORE_EMULATOR_HOST=127.0.0.1:8087 \
FIREBASE_AUTH_EMULATOR_HOST=127.0.0.1:9099 \
node test/support/seed_local_android_family.cjs child@example.test caregiver@example.test
```

Supply the exact synthetic emails from the Auth Emulator. The script rejects
other endpoints, projects, non-synthetic accounts, and existing memberships.
It invokes the existing family service and checks the resulting roster. It
does not seed a mirror, change rules, or modify authentication. This is
privileged test setup, not evidence that pairing through the UI works; the
app's subsequent reads and writes must still pass ordinary Firestore rules.

If there is no external local data-source app on the Android emulator, the
setup requires a Nightscout endpoint. For the family E2E only, start
`python3 tool/testing/local_nightscout_stub.py` from the repository root;
use `http://10.0.2.2:8892` and an empty token on Android. This loopback-only
fixture returns an empty history and rejects writes. Do not enable features
requiring Nightscout write access or use it for medical monitoring.

The checked-in `android/app/src/localFirebase/google-services.json` is a synthetic
configuration for the demo project only. It contains no production credentials;
keep real configuration and any exported user data outside this fixture.
