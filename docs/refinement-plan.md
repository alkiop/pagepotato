# Refinement plan

From Prannoy's notes on the first test build (2026-12-22). Status: **plan only, nothing built.** The polish (part 3) waits for approval of the mockups: "Potato polish mockups", https://claude.ai/artifact/UY56uARqkq7HSJaMvzpL7L (private to Prannoy).

The screens discussed here are on `claude/clever-lamport-qxqpzk`, not yet on `master`. Work starts from that branch.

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

Welcome shows the potato doing a small dance: four still poses, two a second, for six seconds, then it stands still. Only the arms, feet and eyes move, so each step is a small partial refresh. One clean refresh of that area follows when it stops. Tune the speed on the device; if it still ghosts, show the still pose only. This is the one exception to "no animations".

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

- One new token, `top` (about 34u, equal to the side margin), applied in `kit.Screen:layout()` so every screen gets it, and in the reader toolbar.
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

## Order and checks

1. **Setup and spacing.** Teach the mock server login, keys, credentials and the package; unit specs for every case in 1.2 and 1.3; then one real sign-in on Prannoy's server. Test APK.
2. **Home and Library.** Before and after screenshots, with long titles, no covers and an empty library.
3. **Store, Settings, reader.** Same.
4. **Fixes from the device.** Flashing, ghosting, touch targets, colour on Kaleido.

`CLAUDE.md` sections 4 and 13 describe the old wizard and change with step 1. The frontlight fix is being made separately and has to be merged before the first test APK.

## Open questions

- Should Want to read keep a place of its own on Home?
- Should the potato character also appear on empty screens, or only in setup?
- Where does the potato come from? The mockup redraws a picture Prannoy supplied. Confirm it may be used, or change the design, before the art goes in this public repo or a release.
