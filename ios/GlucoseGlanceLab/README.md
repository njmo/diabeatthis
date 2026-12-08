# Glucose glance Apple timing lab

Isolated iOS 26 / watchOS 26 experiment. **Only synthetic data.** Not embedded
in Runner or the production watch application. No Nightscout or Firebase
credentials are used in this lab. Never point the sender at production tokens.

## Prepare on Mac

Generate the standalone Xcode project from `project.yml` with XcodeGen, then
select the lab's development team and provision the lab-only bundle IDs and
app group. The widget targets require Push Notifications capability.
The ActivityKit sender uses the lab application bundle ID and a sandbox APNs
key.

The optional fixture server serves only deterministic synthetic samples.
Run `python3 fixture_server.py --bind <test-network-interface> --cert <cert>
--key <key>` on a test machine with a trusted HTTPS certificate for its
test hostname. Use its `https://<hostname>:8443/glucose-lab` URL in the lab
app. Do not disable TLS verification or use real Nightscout. Configure
the URL separately on iPhone and Watch (App Group is local to each device).
Leave the URL blank for the purely local synthetic baseline. The Mac must have Xcode supporting iOS/watchOS 26; do not change the
production application's signing settings.

1. Install the lab app and add the small widget to iPhone and CarPlay.
2. Add the watch widget as a Smart Stack tile and a watch face complication.
3. Read the private widget token from the lab's app. For ActivityKit, start a
   synthetic activity manually, after enabling the temporary Live Activity option (off by default), and obtain its separate update token. The chosen duration is best effort while the app can execute; manually end the activity when finished. Reopening a terminated lab app defaults to OFF and ends a surviving session, so do not relaunch it during a continuous timing run.
4. Set the sender's `LAB_APNS_DEVICE_TOKEN`, `LAB_APNS_TEAM_ID`,
   `LAB_APNS_KEY_ID` and `LAB_APNS_KEY_PATH` privately. Keep the APNs .p8
   outside the repo. The sender automatically renews its short-lived JWT.
5. Run `python3 send_synthetic_push.py widget --count 96 --output /tmp/widget-lab.csv`.
   For the paired watch's own widget token use `watch-widget`; for an active
   Live Activity use `activity`. Compare separate synthetic ActivityKit runs with
   `--activity-priority 5` (default) and `--activity-priority 10`; widgets always use 5.
   Never capture or commit tokens.
6. Baseline: with five-minute timeline requests and without push, repeat for eight hours.
   For the push experiment enable the 30-minute fallback toggle, then send every
   five minutes for eight hours; use separate baseline and experimental runs.
   Then repeat for a full day, including disconnected watch, lock, Low Power,
   reboot and no debugger. For ActivityKit, separately measure session expiry
   after eight hours rather than automatically renewing it.

The logged timeline callback time is **not** the visible render time. Observe
the displayed synthetic sample times independently (e.g. timestamped
screenshots with a test-only camera or manual observer). Record the source
slot, send time, HTTP response, timeline generation, first observed display
and stale indicator for each surface. APNs HTTP 200 only acknowledges
acceptance, not delivery. Calculate median and p95 latency and proportion of
new slots visible within five minutes. Record absent samples and stale display
as failures, not successful updates. Do not record production data.

## Simulator verification

Xcode 27.2 built all four application/widget targets. The lab was installed
and launched on paired iPhone 18 Pro Max and Apple Watch Series 12 simulators.
The `LabUITests` target tests starting/ending a **local** synthetic Live Activity
(no push token or APNs connectivity required). Run the generated
`GlucoseGlanceLab` scheme's test action on an iOS simulator. This test passed again after the Neon High review changes: the launch default is OFF, the local activity can only be started after explicit opt-in, and the manual end returns to the stopped state. It does not test remote delivery, the WidgetKit update budget, or CarPlay.

## Decision gate

- WidgetKit pushes are opportunistic and budgeted. The prototype tests whether
  the cadence is adequate in practice, not whether the OS guarantees it.
- ActivityKit can display the pushed synthetic state directly, but a real
  activity cannot fetch a new value from Nightscout. Do not put identifiable
  health data in APNs. The production variant requires a separate review of
  Apple's agreements and privacy obligations.
- Simulator compilation and local ActivityKit smoke tests passed. Physical
  device signing and delivery measurements remain required; simulator rendering
  does not prove real delivery latency.

## Visual demonstration (separate from timing)

The Presentation picker offers in-range, above-range, and below-range synthetic
scenarios. Save the selected mode and request a widget reload to preview the
range colors, direction, five-minute delta, and 30-minute graph. Select
**Timing experiment** for all APNs cadence measurements; visual demos are
explicitly not measurement evidence. No production samples are read.

In the selected compact presentation, a valid but expired synthetic sample is
neutral gray, strikethrough, labeled STALE and retains its measurement time.
Direction, delta and graph disappear. A retained sample is removed from the
timeline at 30 minutes of age, best effort; failed reads can reuse a validated
last synthetic sample only within that display window and fixture scope. Missing
or invalid samples show no value.
The production stale-value retention policy still needs a separate safety and
privacy decision across platforms.

## Neutral ActivityKit cache experiment (synthetic A/B)

This is an experiment, not a supported cross-extension scheduling guarantee.
It adds a separate activity mode whose content state contains only a technical
`nonce`; its view reads the same validated synthetic App Group sample created
by WidgetKit. It never accesses Nightscout or real health data.

1. Use the timing experiment, the approved synthetic fixture, and the same
   private lab signing configuration. Add the iPhone widget and CarPlay widget.
2. Start **Start neutral cache-driven activity (experiment)**. Private Activity
   token must be the one for this new activity, not an earlier token. No token
   or key goes into screenshots, command history, or the repository.
3. With the iPhone locked and no debugger / developer refresh override, compare
   these cases across consecutive five-minute slots:
   - WidgetKit push only (cache update but no ActivityKit push).
   - Neutral ActivityKit push only (no new widget fetch).
   - WidgetKit push, independently verify completed synthetic timeline/cache
     write, then one neutral ActivityKit push.
   - Neutral ActivityKit push first, then delayed widget push.
   - Remove the widget, disable or change the fixture, and disconnect network.
4. Use the existing sender's `activity-neutral` kind; one trial at a time
   (`--count 1`, low priority, separate private CSV). Payload has only
   `timestamp`, `event`, and `content-state.nonce`. Never provide a
   stale-date inferred from the time of a neutral heartbeat.
5. Compare actual samples and freshness on Lock Screen, Dynamic Island,
   CarPlay and paired Apple Watch separately; APNs 200 or timeline creation
   alone is not a render result. A stale-date from an earlier activity may
   outlive or hide a newer cache sample. Any stale, ambiguous or falsely
   renewed display is a failure for the intended production path.

The local **Write synthetic cache only (no refresh)** button is an additional
control. It changes only the synthetic cache and deliberately does not call
WidgetKit reload or Activity.update. It is useful before locking the phone;
prefer real widget pushes for measurements with the phone locked.

This path is not connected to Runner or Firebase; no clinical rollout.
