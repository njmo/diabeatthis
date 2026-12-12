# Landing page screenshots

The public landing page is bilingual. It lives in `hosting/public/`
and continues to use the existing Firebase Hosting configuration.

The phone screens come from the application's real Flutter UI. The fixtures use
invented meals, accounts, glucose curves, messages, ingredient data and decision
states. No Firebase account, AI provider or actual Nightscout server is needed.
The meal and day analysis sheets display prewritten fictional analysis results.
The portion scenarios use an in-memory database and never open AAPS.
The activity examples use the actual planning, notification, meal and training
history widgets. The training history uses a fictional glucose trace.
The retrospective meal example opens the form as a sheet from meal history
and uses an invented meal time.
The meal percentages are fictional inputs run through the meal activity rules.
The sample plate photograph was provided for the landing page; its displayed
nutrition values are **fictional**, not a computed nutritional estimate.
The Wear OS views show the actual app and system notifications on an isolated
emulator. The AAPS illustration layers the native DiaBeatThis PiP capture over
the [official AAPS overview screenshot](https://androidaps.readthedocs.io/en/latest/DailyLifeWithAaps/AapsScreens.html#the-main-screen).
The original screenshot and the AAPS documentation license are stored alongside
the other landing page images. No treatment or message was sent.

## Re-render phone screens

Run from the repo root in an isolated worktree with Flutter dependencies ready:

```sh
LANDING_EMOJI_FONT=/path/to/NotoColorEmoji.ttf python3 tool/hosting/render_screens.py
```

The standard Android emoji font can be copied from a test emulator's
`/system/fonts/NotoColorEmoji.ttf`, not a user's phone. The renderer temporarily
sets explicit fonts for a few Flutter test text widgets (the default test font
is Ahem); it restores application files afterward. It also uses the requested
English singular unit label in the marketing example. No shipping app behavior
is changed. Do not run concurrently with app code editing in the same worktree.

`watch_notification_preview.dart` is a separate, local-only Android preview
entrypoint for the actual notification mapper and native PiP renderer. Build
and install it with a dedicated application ID on test emulators only. Use
its buttons to open the system notification detail, scroll to suggested
responses, or launch PiP above Settings. The PiP buttons marked ✓ show a
completed example carb row. Capture both English and Polish.
Do not connect it to a real family or send/accept actual requests.

`WatchMealCaptureInstrumentation.java` captures the ready, waiting and eating
screens directly from the native Wear OS activity. In an isolated test build,
copy it to the Wear `androidTest` source directory and select it as the
instrumentation runner. Run the instrumentation on a Wear OS emulator under a
dedicated application ID and copy the `watch-meal-*` PNGs from its cache.
Run the same instrumentation with `-e capture request` for the pending
consultation on the child’s watch or `-e capture answer` for the opened caregiver
decision. Both captures run in Polish and English.

The share card template lives at `tool/hosting/share_preview.html` (not
deployed). To render it, serve `hosting/public` locally and temporarily serve
this template at the same origin so it can load screen assets. Render at 1200 ×
630 in PL and with `?lang=en`. Check that the resulting PNGs are
`hosting/public/share-pl.png` and `hosting/public/share-en.png`.

## Validate website

```sh
python3 hosting/tests/check_site.py
node --check hosting/public/landing.js
python3 -m http.server 8794 --directory hosting/public
```

The landing pages are at `/` and `/en/`. The walkthroughs are at `/demo/` and
`/en/demo/`. The existing workflow deploys the public directory only after
changes are merged into `develop`.
