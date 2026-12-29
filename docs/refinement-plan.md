# Refinement plan

From Prannoy's notes on the first test build (2026-12-22). Status: **built** (2026-12-22 to 12-29). Tested in the emulator against the mock server; on the Boox only the groundwork build (space, light) was tried. The new sign-in has not met a real BookOrbit yet. Mockups: "Potato polish mockups", https://claude.ai/artifact/UY56uARqkq7HSJaMvzpL7L (private to Prannoy).

Built on `claude/kind-meitner-07ncaz`, which includes `claude/clever-lamport-qxqpzk`.

## The notes

| Note | Answered by |
| --- | --- |
| Wi-Fi setup is irrelevant | 1.1 |
| Only a BookOrbit login should be needed | 1.2 |
| As easy as putting a file on the device | 1.3 |
| Setup should welcome you, not list chores | 1.1, 1.4 |
| More space at the top | 2 |
| Feels unpolished and unprofessional | 3 |

## 1. Setup

### 1.1 Flow

Welcome, Sign in, Library ready. "Step 1 of 4" goes.

Welcome shows a still drawing of the potato reading a book. No animation.

- **Wi-Fi** is not a step. If the device is offline when it needs the server, the page says so and offers the existing Wi-Fi panel, then carries on.
- **File access** is asked for once, before the first download or before looking for a sign-in file. Android requires it for both.
- **Sleep time** and **installing updates** ask when first used.
- **Home app and gestures** become one card on Home that can be dismissed. Settings keeps the full list.

### 1.2 One login

Reader types: address, BookOrbit username, password. Potato then:

1. `POST /auth/login` with `clientKind: "native"`, which answers with a session.
2. `POST /api-keys`: a key named after the device, write access, no expiry, with only the permissions Potato uses (`koreader_sync`, `book_request_access`, and the request-handling ones the account has).
3. `GET /koreader/credentials`. None yet: create one with a random password. One exists: `GET /koreader/plugin-package?origin=...` returns a zip whose `bookorbit_provision.lua` holds the username and `md5(password)`. The existing login is reused, never reset, so other devices stay signed in.
4. Store the key and the sync login in the Android Keystore store, `POST /auth/logout`, forget the password.

Read in BookOrbit's source at tag v3.13.0; **not yet run against a server.** This replaces the 2026-12-18 decision in `bookorbit-api.md` section 1 to ask for both credentials.

Cases that need their own sentence on screen:

| Case | What happens |
| --- | --- |
| Password login is off, or the account uses single sign-on | Offer the sign-in file, or an API key |
| Account may not create API keys | Same |
| Account lacks KOReader sync | Say an administrator has to allow it; reading can't sync without it |
| Sync login too old for the package (server answers 400) | Ask for the sync password once |
| Signing in fails halfway | Revoke the key just made; keep the previous sign-in |
| Key creation capped or limited by server policy | Show the reason, offer the file |

### 1.3 Sign-in file

Looked for in the device's top folder and in Download, when "I have a sign-in file" is tapped and whenever Welcome comes back to the front.

- `potato.txt`, two lines: `server=` and `key=`. The key needs write access, KOReader sync and book requests. The sync login comes from step 3 above. Today's four-line file keeps working.
- `bookorbit.koplugin.zip`, as BookOrbit generates it. Has the address and the sync login but no API key, so requests stay off until the reader signs in from Store.

Potato shows which server the file is for before using it, and deletes `potato.txt` after success. It asks before deleting the zip, since another device may need it.

### 1.4 Library ready

Greets by first name and shows real covers. Loading text changes in place; nothing animates. "Start reading" is available as soon as the book list is in, covers or not.

## 2. Spacing

- One new token, `top` (about 30u, equal to the side margin), applied in `kit.Screen:layout()` so every screen gets it, and in the reader toolbar.
- Goals, Book details, sheets from the top edge and pushed screens are checked for lost rows; page counts come from the remaining height already.
- Setup and Settings use the same title style as the tabs.

## 3. Polish (after the mockups are approved)

| Screen | Change |
| --- | --- |
| Home | Larger current book; one shelf of four with two-line titles; Recently added and Want to read share it |
| Library | Four across, two rows; cloud icon beside the author instead of a pill on the cover; one Sort and filter button, which also holds list or grid |
| Store | One search field for the library first, then requests; My requests as a row with its count; the shelf is named for what it is, books from your own library |
| Settings | Account card on top; three groups; a value on every row |
| Reader | Room above the toolbar; time left in chapter; cover page centred |

Then the same rules for Goals, Book details, Requests and Copies, and for empty, offline and error states. `docs/design.md` is updated with each screen.

## Who builds what

Rule for all of it (the "ponytail" rule Prannoy asked for): the smallest change that fully does the job. Reuse `kit.lua`; no new options, settings or layers; never cut validation, error handling, security or touch target size.

| Part | Owns | Done when |
| --- | --- | --- |
| 0. Groundwork (done) | `theme.top`, title style, launcher frontlight fix (pagepotato-launcher PR 1) | every screen has the space |
| A. Sign-in service | `account.lua`, `bookorbit/auth.lua`, `http.lua`, mock server, specs, `bookorbit-api.md` | a spec for every row of the table in 1.2 and for both files in 1.3 |
| B. Setup | `setup.lua`, `signin.lua`, `checklist.lua`, `potato-reading.svg` | Welcome to library with one login or one file; every failure has a sentence |
| C. Home, Library, Book details, Goals | those four screens | match the mockups; hold up with long titles, no covers, empty library |
| D. Store, Settings, reader | those screens, `requests` views, `quick.lua` | same |
| E. Integration | merges, `design.md`, `CLAUDE.md` 4 and 13, lint, specs, emulator walk through every screen | all green |
| F. Device | the agent on Prannoy's Mac, over adb | APK installed over the old one with `install -r`; screenshots; faults fixed and rebuilt |

A to D run at the same time in separate worktrees; E merges them. F repeats until nothing is left worth fixing.

**Never overnight:** uninstalling or clearing the app, signing the reader out, publishing a release, merging to `master`, changing anything on the BookOrbit server beyond what reading does.

## Tone: slightly goofy

The app stays calm and exact; the potato is where the joke lives. It appears where a page would otherwise be empty: Welcome, an empty library, no requests, no goals, nothing found, offline with nothing to show, all device steps done. One dry line each, always with the plain fact and what to do next. Never in an error that costs the reader something, never over content, never while reading, at most one per screen. No exclamation marks. Still, never animated.

The potato is the one reading a book from the approved Welcome mockup (`icons/potato-reading.svg`), at Prannoy's request. It was drawn after a picture he sent; who made that picture isn't known, so swap the file if the rights turn out to be a problem.

## Decided overnight, easy to change

- Want to read shares Home's shelf with Recently added, as in the mockup.
- The potato also appears on empty screens.
- One real sign-in on Prannoy's server is still to be done by him: nobody else has his password.

## Known and left

- Each "Sign in again" makes a new API key and leaves the old one in BookOrbit, up to its limit of 25.
- After someone else signs in, the previous reader's book files stay on the device without showing in Storage.
- A changed server address, even http to https, counts as a new server: queued changes and downloads are forgotten.
- Android asks for file access before Welcome shows. That comes from the launcher's `MainActivity`.
