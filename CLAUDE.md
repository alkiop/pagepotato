# CLAUDE.md — Margin (working name): a unified BookOrbit reader for Boox

> Working name "Margin". Rename freely; just keep the package name unique (see §9).

## 1. What we're building

A single Android APK, forked from KOReader, that turns a Boox e-reader into a dedicated BookOrbit device. It should feel like a Kindle or Kobo: the person never sees KOReader's UI, Boox's launcher, or Android settings during normal use.

It replaces three things with one seamless app:
- KOReader as the reading engine (rendering, EPD refresh, page turns, highlights)
- The BookOrbit KOReader plugin, the library-sync plugin, and Prannoy's existing custom plugin (from a prior Claude Code session) as one built-in sync and requests layer
- The Boox launcher and the Android settings screens the reader actually needs

### Product principles (apply to every decision)
1. **Invisible app.** It boots as the home screen. Nothing should look like KOReader or Android.
2. **Kindle/Kobo-level minimalism.** Big covers, lots of white space, one clear action per screen, no nested menus deeper than two levels.
3. **Never leave the app.** Wi-Fi, light, sleep, updates, account and storage are all handled in-app. Anything we truly can't do in-app goes into a one-time setup checklist, never into daily use.
4. **One codebase, not bundled plugins.** Existing plugin code is absorbed and rewritten into the app's own modules.
5. **E-ink first.** Minimise full refreshes, avoid animations, design in grayscale first (the device is Kaleido 3 color, so color is a bonus, not a dependency).

## 2. Target device and constraints

- **Device:** Boox Go Color 7 (Gen II). Android 13, Kaleido 3 color E Ink, 1680×1264, physical page-turn buttons, **Wi-Fi only (no cellular)**. Boox's custom Android layer ("Boox OS") sits on top.
- **One user per device.** They sign in once, with their BookOrbit login or a sign-in file (`docs/bookorbit-api.md` §1).
- **Server:** self-hosted BookOrbit on Prannoy's home server. The cloud build sandbox will NOT be able to reach it — see §11.
- **License:** KOReader is AGPL-3.0. This fork stays AGPL-3.0 and public on GitHub. Keep upstream attribution and any vendored plugin licences.
- **Content policy:** the app only talks to the user's own BookOrbit server. Do not add integrations with download sources, indexers or shadow libraries. Requests go to BookOrbit; what BookOrbit does with them is configured server-side. Approving requests and choosing among the copies BookOrbit found is fine, for people whose BookOrbit account and API key allow it; configuring sources is not (decided 2026-12-22).

## 3. Architecture

### Repos
- Fork `koreader/koreader` (frontend, Lua).
- Fork `koreader/android-luajit-launcher` (the Android shell: manifest, Java/Kotlin glue, APK packaging) only where needed for launcher, Wi-Fi and system-settings work.
- Avoid forking `koreader-base` unless a change is impossible otherwise.

### Code layout (optimised for rebasing on upstream)
- All new Lua lives under `frontend/apps/margin/` (shell, screens, sync, settings) plus `frontend/ui/elements/` overrides only if unavoidable.
- Upstream files are patched as little as possible. Every core patch:
  - Is a small hook ("if Margin is active, call Margin's version"), not a rewrite
  - Is listed in `docs/core-patches.md` with the reason
- Android-side changes live in a clearly named package (e.g. `org.margin.system.*`).

### Layers
1. **Shell:** replaces `FileManager` as the start screen. Owns navigation between Home, Library, Requests, Settings.
2. **Reader chrome:** replaces KOReader's top/bottom reader menus and config panels with a minimal overlay (see §5). Keep `ReaderUI` and the rendering engines untouched.
3. **BookOrbit service:** one module for auth, catalogue, delivery, progress, highlights, reading sessions and requests. Rewritten from the three plugins, not wrapped.
4. **System service:** Wi-Fi, frontlight/warmth, sleep timeout, battery, storage, updates. Lua UI on top of an Android bridge.
5. **Developer escape hatch:** a hidden gesture plus PIN opens stock KOReader menus, for debugging only. Off by default in release builds.

## 4. Screens (the whole app)

### First-run setup
1. Welcome: "Sign in", or "I have a sign-in file".
2. Sign in with one BookOrbit login: address, username, password. Potato gets its own API key and sync login from that. Or use a file: `potato.txt` or BookOrbit's KOReader plugin zip.
3. Library ready: first sync, a greeting by name and covers, then "Start reading" lands on Home.

Wi-Fi is not a step; it's offered when the device is offline. The one-time Boox steps (§7: default home app, permissions, gestures and navball off) aren't part of setup: they live in Settings → Device setup and as a dismissible card on Home.

### Home
- "Continue reading" hero card: cover, title, % read, time left in the book
- One shelf of four: Recently added (includes newly fulfilled requests, marked "New") or Want to read
- A device setup card until it's done or dismissed
- Status in the header: Wi-Fi, battery, clock. Tapping it opens quick settings, with last sync and Sync now

### Library
- One "Sort and filter" sheet: sort (newest, title, author), filters (reading / on device / not downloaded / finished), covers or list
- Collections and series from BookOrbit
- Tapping a cloud book downloads it, then opens it. Long-press: remove download, mark finished, book details

### Book details
- Cover, title, author, description, series, progress, download/remove, open

### Requests (the Store tab)
- One search: own library first, then BookOrbit's metadata search → "Request"
- My requests, a page of its own, with status: waiting, approved, on its way, being checked, ready, declined, couldn't get it
- With the right permissions: approve or decline requests, and choose a copy from what BookOrbit found (score, source, format, size)
- Fulfilled books download automatically and appear on Home
- Mirror whatever the BookOrbit iOS app's native request flow does, so behaviour is consistent across devices

### Reader overlay (tap centre)
- Top: Home, Text ("Aa"), Contents, Notes, Search, Bookmark
- Bottom: chapter, time left, progress scrubber with chapter ticks, page and %
- One "Aa" panel: font, size, line spacing, margins, alignment, bold
- Light (brightness and warmth) is in quick settings: swipe down from the top
- Highlights/notes list
- Nothing else. Advanced KOReader options stay behind the escape hatch.

### Settings
- Account card (name, server, sign in again, sign out)
- Device: Wi-Fi, Light, Sleep, Device setup
- Reading: Text and page, Request books in
- Potato: Sync, Storage, Updates, About (version, licences, source link)

### Sleep screen
- Investigate whether Boox lets an app set the sleep/lock image. If yes, show the current book's cover (Kindle/Kobo style). If not, document it and leave Boox's setting alone.

## 5. Visual design

- Grayscale-first system: 3–4 grays, 1 accent used sparingly, works on Kaleido 3 without color.
- One serif reading font default, one clean sans for UI. Large touch targets (≥ 48dp equivalent).
- No animations, no spinners that tick; use static "Syncing…" states and partial refreshes.
- Use KOReader's EPD/refresh handling (Onyx support already exists). Full refresh only on screen changes and every N page turns (user setting).
- Write `docs/design.md` with the tokens and a screen-by-screen spec before building UI, and keep it updated.

## 6. System settings in-app — feasibility notes

Android restricts what a normal app can do. Investigate in M0 and document results in `docs/system-access.md`.

- **Wi-Fi on/off, scan, connect, forget:** For apps targeting SDK 29+, `WifiManager.setWifiEnabled`/`addNetwork` are blocked. Apps targeting SDK ≤ 28 can still use them on newer Android (verify on Android 13 + Boox). Sideloaded apps aren't bound by Play's target-SDK rule.
  - **Plan A:** check KOReader's launcher target SDK. If raising/lowering to 28 is viable, build a full in-app Wi-Fi screen. Scanning needs location permission and location services on.
  - **Plan B:** Device Owner mode, set once via `adb shell dpm set-device-owner` (requires no accounts on the device). Gives Wi-Fi config and lock-task (kiosk) mode. Document setup clearly; it's opt-in.
  - **Plan C (fallback only):** Android's Wi-Fi settings panel (`Settings.Panel.ACTION_WIFI`) as a bottom sheet over the app.
- **Frontlight and warmth:** KOReader already drives Onyx lights. Reuse it.
- **Sleep timeout:** `WRITE_SETTINGS` (granted once in setup) → `Settings.System.SCREEN_OFF_TIMEOUT`.
- **Battery, storage:** read-only, straightforward.
- **Status bar / notification shade:** immersive fullscreen. Fully blocking the shade likely needs lock-task mode (Plan B).
- **Bluetooth, date/time:** out of scope unless trivial. Default to automatic time.

Report which plan works before building the Wi-Fi UI. Do not silently fall back to Plan C.

## 7. Launcher behaviour

- Register a `HOME` + `DEFAULT` intent filter so Margin can be the default home app.
- On boot and on Home button: open the Home screen (or resume the open book if the device slept mid-book).
- If the Boox system intercepts gestures or shows its navball, the setup checklist tells the user how to turn them off once.

## 8. Sync and connectivity policy

Device is Wi-Fi only, but write the policy so a cellular Boox (e.g. Palma 2 Pro) works later. Modelled on Kindle's Whispernet era: small sync traffic always, big downloads on Wi-Fi.

- **Always (any connection):** progress, highlights/notes, reading sessions, ratings, request submission and status.
- **Wi-Fi only by default:** book downloads over 10 MB, cover backfills, app updates. Under cellular, small books download; larger ones queue with "Waiting for Wi-Fi".
- Detect metered networks via `ConnectivityManager.isActiveNetworkMetered`, not "is this cellular".
- **Triggers:** on opening/closing a book, on wake, every 30 min while awake on Wi-Fi, and manual sync. No background polling while asleep.
- **Offline:** everything works on downloaded books. Changes queue locally and replay on reconnect. Last-write-wins for progress, with BookOrbit as source of truth for conflicts.

## 9. Updates and distribution

- Unique package name (e.g. `xyz.thakore.margin`) and app name, so stock KOReader can coexist.
- Signed release APKs on GitHub Releases. Keystore lives in GitHub Actions secrets, never in the repo.
- In-app updater: check GitHub Releases on Wi-Fi once a day and in Settings → Updates. Show the changelog and install with `REQUEST_INSTALL_PACKAGES`. Reuse KOReader's OTA code if it fits; otherwise write a small one.
- Version scheme: `<upstream KOReader version>-margin.<n>`.

## 10. Upstream rebase strategy

- Track `koreader/koreader` stable releases. Rebase on each, not on every nightly.
- `scripts/rebase-upstream.sh` does the fetch/rebase and runs the test suite.
- CI job that builds against the latest upstream stable weekly and opens an issue if it breaks.

## 11. Build and test environment

- **Try the cloud sandbox first (M0).** Build stock KOReader's Android APK unchanged. KOReader's Android build needs the NDK/SDK and downloads many third-party sources; the sandbox network allowlist may block some.
- **If blocked:** say exactly which downloads failed, then pivot to a GitHub Actions workflow using KOReader's official Android build container. Write that workflow in M0 either way.
- **Server access:** the sandbox can't reach the home BookOrbit server. So:
  - Write `docs/bookorbit-api.md` from BookOrbit's source/docs and Prannoy's existing plugin code (endpoints, auth headers, payloads for requests, delivery, progress, annotations).
  - Build a small mock BookOrbit server for tests and use it in CI.
  - Real-device testing happens on the Boox against the real server. Give Prannoy a short test script for each milestone.
- Tests: Lua unit tests (KOReader's busted setup) for the BookOrbit service and connectivity policy; mock-server integration tests in CI.

## 12. Milestones

Each milestone ends with a release APK on GitHub and a device test checklist.

- **M0 — Feasibility.** Stock KOReader APK builds (sandbox or Actions). Report on: target SDK, Wi-Fi Plan A/B/C, sleep-screen image, HOME intent on Boox. Import the existing plugin code and write `docs/bookorbit-api.md`.
- **M1 — BookOrbit service.** Unified auth, catalogue, download, progress, highlights, sessions, requests, all against the mock server. Port behaviour from the three plugins.
- **M2 — Shell.** Home, Library, Book details, Requests screens. Launcher intent. Boots into Home.
- **M3 — Reader chrome.** Minimal overlay, Aa panel, light panel, TOC, highlights list. Stock menus behind the escape hatch.
- **M4 — System settings.** Wi-Fi (per M0 result), sleep, storage, battery, about.
- **M5 — Setup wizard and connectivity policy.**
- **M6 — Updater and release pipeline.** Signed builds, in-app update, rebase script, weekly upstream CI.
- **M7 — Polish.** Design pass against `docs/design.md`, refresh tuning, empty/error states, performance on device.

## 13. Definition of done

On a factory-fresh Go Color 7 Gen II:
1. Install the APK, sign in with a BookOrbit login or a sign-in file, and do the steps in Settings → Device setup.
2. Press Home → Margin's Home screen appears. No Boox launcher.
3. Request a book in Margin → approve it in BookOrbit → it appears on Home and downloads automatically.
4. Read a chapter and highlight a passage.
5. Open the BookOrbit iOS app: progress and the highlight are there.
6. Read further on iOS → reopen on the Boox → it offers to jump to the newer position.
7. Change Wi-Fi network, brightness and sleep timeout without leaving the app.
8. Publish a new release on GitHub → the device offers the update and installs it.

## 14. Working rules for Claude

- Small commits with clear messages. Never force-push `main`.
- Never commit secrets, API keys, server URLs or the keystore.
- Store the API key with Android Keystore-backed encryption, not plain KOReader settings.
- When something isn't possible (an Android restriction, a missing BookOrbit endpoint), stop, write it up in `docs/`, and propose options rather than quietly working around it.
- Keep `docs/core-patches.md`, `docs/bookorbit-api.md`, `docs/system-access.md` and `docs/design.md` current.

## 15. Inputs needed from Prannoy

- [x] Frontend fork: `alkiop/pagepotato` (forked from `koreader/koreader`, formerly named `koreader-reborn`)
- [x] Launcher fork: `alkiop/pagepotato-launcher` (public), seeded 2026-12-18 with upstream `koreader/android-luajit-launcher` history up to `e1ae6a9`, the commit this repo pins. Not a GitHub-linked fork; update by fetching upstream and rebasing.
- [x] Existing plugin: received 2026-12-18. It's the official BookOrbit plugin 2.6.0, unchanged (see `docs/bookorbit-api.md`), so M1 ports from the official BookOrbit and library-sync plugins.
- [x] BookOrbit version running on the server: 3.13.x
- [x] Final app name: **Potato** (decided 2026-12-22). Use it wherever this brief says "Margin" for the app's name.
- [ ] Package name: proposed `xyz.thakore.potato`, not yet confirmed
