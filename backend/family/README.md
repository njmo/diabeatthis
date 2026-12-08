# Family pairing backend

This codebase provides Google-authenticated, App Check-enforced callable endpoints in `europe-west1`:

- `createFamilyInvite`: child-owned family activation and a five-minute, single-use QR secret; explicit UI action only.
- `requestFamilyJoin`: reserve an invitation for the authenticated candidate; no access is granted.
- `decideFamilyJoin`: first manager approved by the child; subsequent managers approved by an active manager.
- Family status is read through Firestore SDK from the caller's `familyStatusViews/{uid}` projection.
- `disconnectFamilyMember`: server-authorized unlinking: a caregiver can leave their own family, including when they are the only caregiver.
- `finalizeFamilySetup`: confirm that setup context grants no special removal authority.

Profiles come from Firebase Auth's Google provider, not client data. Both parents are managing caregivers. One family per account, maximum six members including the child. All writes and reads are backend-only. Invitations retain only a secret hash; they contain no child UID in the QR. A stolen QR can cause a pending request or denial of service until replaced, but cannot grant access without explicit approval. Verify the displayed Google email before approving.

Children cannot remove an approved caregiver, including during initial setup. Client-supplied initialSetup flags are rejected. A pending first-caregiver request can be rejected before approval; only managing caregivers may disconnect approved accounts. The child row on a caregiver phone unlinks the caller, never deletes the child. A local setup state, reinstall or regenerated invite never grants removal permissions. When the last caregiver leaves, pending invitations are cancelled; a new caregiver needs a fresh QR and explicit first-caregiver approval. Losing an account without access to sign in still requires a future verified recovery workflow; there is no insecure reset endpoint.

## Test locally

```sh
npm ci
npm test
npm run test:rules
```

The emulator command uses the isolated `demo-diabeatthis-family` project, not production. It tests deny rules and real concurrent Firestore transactions. Node 22 and a compatible Java runtime are required.

For Firestore SDK mirror and planning reads, start the local Functions
and Firestore emulators with this revision's family code, rules, and indexes
before starting the updated apps. Run the paired child once so its registration
backfills pending and recent canonical plan statuses, and its meal header
export completion resumes any historical header scan. The caregiver may see
family data as unavailable until these projections are ready. A child connected
to an older backend retains pending plans server-side and pauses discovery
until registration can confirm the projection.

## Production release

No deployment is performed automatically. Review the actual deployed Firestore rules before publishing: Firebase rules replace the complete ruleset. The supplied ruleset denies all direct client access, including unrelated paths, and must not be merged with a permissive wildcard. The existing ingredient catalog uses Admin-backed callables and is a separate function codebase.

Confirm the intended Firebase project, Google authentication, App Check registrations (including pilot/debug distribution), billing and service-account permissions before release. Never disable App Check enforcement to make pairing work. Root `firebase.json` defines the family function codebase and the Firestore rules used by the family and shared catalog clients.

Do not enable production callables while older permissive Firestore rules are deployed. Run a staging two-device test: first approval, second manager approval, rejected/expired/stolen invite, revoked user, Google account switch and app pause/resume. Keep invitations/rate-limit data subject to a defined retention policy; expiry checks use server time independently of cleanup.

## Messages and notifications

### Family chat implementation (source only, not deployed)

Chat configuration is read through the Firestore SDK. The local Functions
backend no longer exports `getFamilyChatConfig`. The session reads the current
family, account preferences, policy, and per-member chat profiles. A Firestore
server timestamp supplies the retention clock. The profile exposes display
name, photo, role, epoch, and availability. The account preferences remain
private. Changes to chat availability update both documents atomically.

For testing on a fresh emulator, pair the accounts to create their membership
and chat profiles. The mirror publisher includes search prefixes when it
publishes ingredients. The rollout and remaining callable exports are tracked
in `docs/typed-mirror-migration-plan.md`.

This is an incremental implementation. Push dispatch, physical cleanup and the
production client integration have later gates in
`docs/family-messaging-implementation-plan.md` at the repository root. Do not
roll out the feature before those gates pass. No Firebase deployment is implied
by a source commit. Test with Node 22 and Java 21 or newer; `npm run test:rules`
uses the isolated `demo-diabeatthis-family` emulator project.

The previously deployed pairing increment has no public chat endpoint. Direct message writes, device-token changes and notification jobs are denied. No arbitrary recipient UID, push token or FCM topic is accepted by a pairing callable. Messaging derives recipients from the current family roster server-side and must check revocation again at dispatch. Previously viewed data cannot be recalled from another device.

## Membership cutover

The current app and V2 callables use `users/{uid}/family/current` for the
account's family ID and role. During cutover, V2 maintains the old
`familyAccounts/{uid}` link for previously deployed callables. Existing
families keep their IDs and rosters.

`node tools/migrate_family_membership.cjs PROJECT_ID --dry-run` checks legacy
links against the family roster and member records. Run with `--apply` to
create missing membership links and chat profiles. The migration uses
Application Default Credentials, skips conflicts, and never overwrites or
removes documents. Child devices publish their retained Drift history to the
new family mirror after the upgraded apps start.

## Deployment record — 6 November 2026

Deployed all six family callables to `diabeatthis-e634c`, region `europe-west1`, Node.js 22 (second generation), together with the reviewed Firestore rules. The prior production rules already denied all direct client access. The ingredient-catalog functions were retained and remain active. Google authentication and billing were already enabled; existing App Check provider settings were retained, and callable enforcement remains enabled.

Post-deployment checks confirmed all six functions are ACTIVE, all six reject unauthenticated callable requests with HTTP 401, forged credentials are rejected with HTTP 401, and unauthenticated direct Firestore family reads return HTTP 403. The runtime identity has the existing project permissions needed for Auth and Firestore. These checks did not create family records. A positive two-device pairing test using Google accounts and the updated application is still required. No application installation was performed.

### Self-unlink correction — 6 November 2026

The caregiver's child-row Disconnect action resolves to the authenticated caregiver's membership, including for the sole caregiver. Explicit `self`, the caller UID and the caller's own family child UID are supported for compatibility with the previously installed client. Foreign family identifiers remain rejected, and the child's account and data are preserved. Leaving as the sole caregiver cancels open or pending invitations; re-pairing requires a fresh invitation. The corrected `disconnectFamilyMember` and `getFamilyStatus` functions have been deployed after explicit approval.

The compact themed QR is automatically revealed after expansion. An actual emulator-generated code was decoded successfully by the system barcode detector. Approval uses one explicit action alongside the Google identity. The emulator test application was updated while retaining its data; no update was installed on the physical caregiver phone.


## Selective mirror and caregiver plans

The current source reads and writes shared records through the Firestore SDK at `families/{familyId}/entries/data/{kind}/{mirrorId}`. The seven mirror and planning callables listed in the deployment record below have been removed from the local source. Their production retirement is part of the coordinated cutover.

The family chat ingredient picker queries `families/{familyId}/entries/data/ingredients` through the Firestore SDK for the active consent generation. The typed publisher writes the search prefixes with each ingredient.

The caregiver writes an allowed draft to the record's own collection. The child's phone applies it to Drift and publishes the assigned domain ID to the same Firestore document. Edits reference the last published change token. Firestore rules constrain writes by family membership, role and active sharing consent. See the migration plan for acceptance gates.


### Planning deployment record — 6 November 2026

The approved deployment to `diabeatthis-e634c` created `registerFamilyMirror`, `publishFamilyMirror`, `fetchFamilyMirror`, `submitFamilyPlan`, `fetchFamilyPlans`, `claimFamilyPlan` and `acknowledgeFamilyPlan` and updated the family rules. At deployment, the seven functions rejected unauthenticated calls, and the rules denied unauthenticated reads of mirror and plan data. This is a historical deployment record.

The ARM64 Android profile APK built successfully. No application was installed on either device. Start acceptance testing with family sync enabled on the child and Family plans open on the caregiver.

### Typed family publication cutover

The child publishes to `families/{familyId}/entries/data`. First child approval creates `mirror/source` and `typedMirrorControls/{sourceId}` in that family. Physical deletes use `typedMirrorDeleteProofs/{sourceId}`.

Build the app with the matching `FAMILY_MIRROR_CUTOVER_PROJECT` and `FAMILY_MIRROR_PUBLISHER_EPOCH`. The cutover expects a clean re-pair with the local Drift data retained. Existing cloud records are removed separately.


### Chat retention rollout

Finite retention uses the Firestore Timestamp field `retentionDeleteAfter` on chat messages and older inbox copies. The notification dispatcher sets the deadline for new messages. Changing the policy starts a family-scoped pass that deletes overdue messages and their copies and updates remaining deadlines. This pass preserves the shared cycle deadline and calculates the rolling deadline from the original creation time. Unlimited retention clears finite TTL on surviving documents.

After the phones are upgraded, deploy the Firestore rules and TTL configuration with the updated dispatcher. Policy changes are processed by the managing caregiver through the Firestore SDK. Remove the previously deployed retention functions only at production cutover. Legacy data is removed manually after cutover.

## Optional glucose glance (source only; do not deploy without staging)

Child consent is separate from meal decisions, chat and mirror publication.
The child writes `families/{familyId}/glucoseConsent/current` with its current
membership epoch and a monotonically increasing revision. A new eligible
CGM sample can write the latest server-time invalidation
`glucoseSignal/current` (minimum 240 seconds between writes); neither document
contains the measured glucose, source measurement time, trend or Nightscout
credentials. The signal timestamp and cadence are sensitive metadata.
`dispatchGlucoseSignal` revalidates the child consent/membership and chooses
only current caregiver installations with `glucosePush:true`. It records
one latest dispatch marker, not a growing per-reading history. Delivery uses
a collapsed normal-priority FCM data message containing only
`{"type":"glucose_available"}`. Delivery and refresh are best effort;
this is not a medical alarm. On receiving the signal the caregiver checks
server admission and local scope, reads HTTPS Nightscout using configured
credentials and rechecks admission before local native presentation.

FireStore/APNs/FCM are not a guaranteed five-minute transport. Test
the production-like Android flow on a synthetic staging family, including
Doze, delayed Nightscout upload, disconnect, account changes and revoked
consent. Older clients can remove unfamiliar fields from shared push slots;
the resulting loss of subscription is fail-closed, and a current client
must renew its opt-in registration. Apple experiments use the separate
`ios/GlucoseGlanceLab` synthetic project, never real health values in APNs.

### Apple WidgetKit — separate opt-in transport

Three additional exports are source-ready, disabled by default:
`registerAppleGlucoseWidgetV1`, `checkAppleGlucoseWidgetV1`,
`dispatchAppleGlucoseWidget`. The server-only registry/grant documents
contain APNs token, bounded metadata and a grant digest, never Nightscout
credentials or glucose. App Check and Firebase Auth are verified before
registration. Widget admission verifies the grant, membership, consent and
account before/after the read. The direct dispatcher is independent of FCM.

- Firebase Secret Manager: `APPLE_WIDGET_TICKET_KEY`,
  `APPLE_WIDGET_APNS_PRIVATE_KEY`. Required when deploying the corresponding
  functions, even if the gate is off. Do not add these to GitHub Secrets.
- Params: `APPLE_WIDGET_PUSH_ENABLED=false`,
  `APPLE_WIDGET_APNS_ENVIRONMENT=sandbox`,
  `APPLE_WIDGET_APNS_TEAM_ID`, `APPLE_WIDGET_APNS_KEY_ID`,
  `APPLE_WIDGET_APP_CHECK_APP_ID`.
- Optional silent iOS Live Activity FCM fallback:
  `APPLE_LIVE_ACTIVITY_FALLBACK_ENABLED=false` server gate, independent
  client build gate, per-family 20 minute cadence, session expiry <= 8 hours.
  The APNs payload is background priority 5 with no alert or glucose.
- Use explicit staging project and synthetic device pairing. Never blindly
  deploy the complete family codebase to production: secret binding,
  existing function compatibility and rule tests are separate release gates.
  See `docs/ios-glucose-glance-signing-plan.md`.
