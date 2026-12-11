# Landing page screenshots

The public landing page is bilingual. It lives in `hosting/public/`
and continues to use the existing Firebase Hosting configuration.

The phone screens come from the application's real Flutter UI. The fixtures use
invented meals, accounts, glucose curves, messages, ingredient data and decision
states. No Firebase account, AI provider or actual Nightscout server is needed.
The sample plate photograph was provided for the landing page; its displayed
nutrition values are **fictional**, not a computed nutritional estimate.
The two Wear OS views are genuine system notification previews on an isolated
emulator. The AAPS illustration incorporates the actual native DiaBeatThis PiP
card, captured while a harmless system Settings screen was used as its target;
it is not a real AAPS treatment screen. No treatment or message was sent.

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
responses, or launch PiP above Settings. Capture both English and Polish.
Do not connect it to a real family or send/accept actual requests.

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

Local routes: `/`, `/en/`, both existing privacy pages. The existing workflow
deploys the public directory only after changes are merged into `develop`.
