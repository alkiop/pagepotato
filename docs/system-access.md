# System access on the Boox Go Color 7 (Gen II)

Status: **Plan A is built and tested on an Android 13 emulator (§0). Nothing has run on a Boox yet.** Sections 1–9 are the M0 desk research it is based on, with every conclusion labelled:

- **Confirmed (code):** read directly from this repo or the launcher submodule.
- **Expected (AOSP):** follows from Android 13 framework behaviour; should hold unless Boox changed it.
- **Unknown (Boox):** depends on Onyx's customised Android layer. Must be tested on the device. The test is given.

Section 9 is a single on-device test script that resolves every "Unknown".

---

## 0. What is built

The UI calls `frontend/apps/margin/system.lua`. On Android that goes through one JNI method, `MainActivity.systemCall`, to `org.margin.system.SystemBridge` in `alkiop/pagepotato-launcher`. On a desktop it is an in-memory fake.

| Area | How | Limits |
| --- | --- | --- |
| Wi-Fi | Plan A: `targetSdk 28` (`compileSdk` still 30) and the legacy `WifiManager` calls | Lists and forgets only networks Potato added. `connect()` returning true means Android accepted the network: a wrong password shows up only as "never connects". WEP and user-name (EAP) networks are refused with a message. There is no fallback to Android's Wi-Fi panel. |
| Secrets | AES-256-GCM, key in the Android Keystore, ciphertext in app-private preferences (`margin_secrets`) | Uninstalling Potato deletes them. |
| Home app | `HOME` + `DEFAULT` filter; `RoleManager` dialog, else Android's home settings page | Pressing Home while Potato runs broadcasts `HomePressed` in Lua: Android resumes the app right after, and `device.lua` asks then. KOReader's own event channel drops codes that koreader-base doesn't know. |
| Permissions | all-files access, `WRITE_SETTINGS`, location, install: check and open the right system screen | After two refusals Android stops showing the location dialog, so Potato's own page in Android settings opens instead. |
| Sleep timeout | Writes `SCREEN_OFF_TIMEOUT` directly | Unlike KOReader's `Timeout.kt`, it stays when the app is left. |
| APK install | KOReader's `ApkUpdater` and FileProvider | Android always asks for confirmation. |

**Living next to stock KOReader:** the application ID is `xyz.thakore.potato`, the FileProvider authority derives from it, and data lives in `/sdcard/potato`. The Kotlin/JNI namespace stays `org.koreader.launcher`, which is internal.

**Changes to upstream launcher files:** `app/build.gradle` (application ID), `build.gradle` (`targetSdk`), `AndroidManifest.xml` (permissions, icon, HOME filter), `MainActivity.kt` (`systemCall`, `onNewIntent` notes a Home press, and the all-files check now looks at the Android version only, because KOReader's check also needed `targetSdk` 30), `LuaInterface.kt`, `ApkUpdater.kt` (install a given path), the splash icon.

### Emulator results

Android 13 (AOSP, API 33), `tools/margin/android-smoke.sh`:

| Works | Detail |
| --- | --- |
| Wi-Fi, Plan A | On, off, scan, connect, save and forget all work with `targetSdk` 28. Networks saved outside Potato can be used, not changed or forgotten. |
| Secrets | Round trip, survive a reboot, never on disk in plain text. |
| Sleep timeout, permissions, settings screens, install dialog | As described above. |
| Home app | Android's own "Set Potato as your default home app?" dialog; Potato starts by itself after a reboot. |

The first Home press after becoming the home app makes Android start a second instance, in a home task. Potato closes the old one and restarts its process; `stateNotNeeded` in the manifest makes Android bring the screen back.

### Still unverified on Boox

Everything in §9, above all: whether Onyx's Wi-Fi service honours `targetSdk 28` (A1–A4), whether its Home button and boot use the default home app (H1–H3), and whether its power manager respects the timeout (S1). If A1 fails, stop and choose between Plan B and Plan C; the app reports the refusal, it does not work around it.

---

## 1. The launcher today

Upstream state at `e1ae6a9`, before the changes in §0.

| Item | Value | Where |
| --- | --- | --- |
| `compileSdk` / `targetSdk` | **30 / 30** | `build.gradle` `ext.compileSdk = 30`, `ext.targetSdk = 30` |
| `minSdk` | 18 | same |
| `applicationId` | `org.koreader.launcher` (hard-coded) | `app/build.gradle` |
| NDK | r23c (`23.2.8568313`) | `app/build.gradle`, container `ANDROID_NDK_HOME=/opt/android-ndk-r23c` |
| Main activity | `.MainActivity` (NativeActivity), `launchMode="singleInstance"`, filters: `MAIN`+`LAUNCHER`(+`LEANBACK_LAUNCHER`), `VIEW` for ebook MIME types | `app/src/main/AndroidManifest.xml` |
| Permissions | `INTERNET`, `ACCESS_NETWORK_STATE`, `WRITE_SETTINGS`, `MANAGE_EXTERNAL_STORAGE`, `QUERY_ALL_PACKAGES`, legacy storage ≤ API 29; `rocks` flavour adds `REQUEST_INSTALL_PACKAGES` | manifests |
| Wi-Fi | **No `CHANGE_WIFI_STATE`, no `ACCESS_WIFI_STATE`.** "Turn Wi-Fi on/off" opens `Settings.ACTION_WIFI_SETTINGS` (leaves the app). Frontend: `hasSeamlessWifiToggle = no` | `ActivityExtensions.kt:187`, `frontend/device/android/device.lua:81,319` |
| Screen timeout | Already implemented: writes `Settings.System.SCREEN_OFF_TIMEOUT` (2–45 min) on resume and restores the system value on pause; needs `WRITE_SETTINGS` (granted via `ACTION_MANAGE_WRITE_SETTINGS`) | `Timeout.kt`, `device.lua:276` |
| Go Color 7 Gen II | Recognised: `BRAND=onyx MODEL=gocolor7_2` → `ONYX_GO7GEN2`; lights → `OnyxAdbLightsController` (brightness + warmth); EPD → the Onyx/Qualcomm controller group; `HAS_COLOR_SCREEN = true` | `DeviceInfo.kt:493`, `LightsFactory.kt:27`, `EPDFactory.kt:136`, `DeviceInfo.kt:847` |
| In-app updates | `ApkUpdater.kt` exists (`IN_APP_UPDATES=true` in `rocks`) | `app/build.gradle` |

**Conclusion: a launcher fork (`alkiop/pagepotato-launcher`) is needed.** Every system item in CLAUDE.md §6–7 needs Android-side changes: a unique `applicationId` (hard-coded today), a HOME intent filter, Wi-Fi permissions and a bridge, and possibly a different `targetSdk`. None of that can be done from Lua.

---

## 2. Wi-Fi: Plans A / B / C

The framework rule on Android 10–14 (`WifiServiceImpl`, **Expected (AOSP)**): `setWifiEnabled`, `addNetwork`, `updateNetwork`, `enableNetwork`, `disableNetwork`, `removeNetwork` and `disconnect`/`reconnect` succeed only if the caller is **(a)** privileged/system, **(b)** device owner or profile owner, or **(c)** targeting **SDK ≤ 28** (`isTargetSdkLessThan(Q)`). Otherwise they return `false` / `-1` and do nothing. Scanning results need location permission *and* the system location toggle on, for every app.

### Plan A: lower `targetSdk` to 28

**What it gives:** on/off, connect to a network with a password, forget networks we added, all fully in-app.

**What it costs:**

| Area | Effect of targetSdk 28 on Android 13 | Severity |
| --- | --- | --- |
| Install | Allowed. Android 14 blocks only `targetSdk < 23`; Android 15 blocks `< 24`. No "built for an older Android" dialog (shown only below 23). | OK |
| Storage | Better, not worse: apps targeting ≤ 29 keep legacy external storage even on Android 11+. But the manifest's `READ/WRITE_EXTERNAL_STORAGE android:maxSdkVersion="29"` refers to the *device* SDK, so on Android 13 those permissions aren't declared. Keep relying on `MANAGE_EXTERNAL_STORAGE` (all-files access), which Settings, Device setup asks for. | Test |
| Scanning | `startScan()` is throttled to 4 calls per 2 minutes in the foreground. Results need `ACCESS_COARSE_LOCATION` (fine for ≤ 28) granted at runtime **and the system Location toggle on**. `NEARBY_WIFI_DEVICES` only applies to targetSdk ≥ 33. | Asked on the Wi-Fi page |
| Forgetting networks | A legacy app can only modify or remove networks **it created**. Networks saved in Boox Settings show in `getConfiguredNetworks()`? **No**: since Android 10 that returns only the caller's own networks for non-privileged apps. So "forget" only works on networks added through Margin. | UX caveat |
| Saved-network list | Same: Margin can't list networks saved by Boox Settings. It *can* show the connected SSID (`WifiManager.getConnectionInfo`, needs location permission) and scan results. | UX caveat |
| Behaviour changes 29–30 we lose | Background location limits, package-visibility filtering (we declare `QUERY_ALL_PACKAGES` anyway), scoped-storage enforcement: none are features we rely on. | OK |
| Play Store | Irrelevant: sideloaded. | OK |
| KOReader code | `Build.VERSION.SDK_INT` checks are runtime, unaffected. `compileSdk` can stay 30 (or go up); only `targetSdk` drops. | Low |

**Boox risk, Unknown:** whether Onyx kept the legacy-target exemption in their `WifiServiceImpl`. Tests A1–A4 in §9.

### Plan B: device owner

Set once via `adb shell dpm set-device-owner xyz.thakore.potato/org.margin.system.AdminReceiver`. Requires a `DeviceAdminReceiver` and **no accounts** on the device (a Google account added for Play blocks it; the Onyx cloud account is app-level and probably doesn't count, **Unknown (Boox)**).

**What it gives (Expected (AOSP)):** all Wi-Fi calls at any `targetSdk` (DO is exempt), including editing networks Margin didn't create. Also:
- **Lock-task (kiosk) mode:** `setLockTaskPackages` + `startLockTask()` hides the status bar and notification shade and disables Home/Recents for other apps. The only way to fully block the shade (§6).
- **Forced home app:** `addPersistentPreferredActivity(HOME)` makes Margin the launcher without the user choosing.
- **Silent updates:** a DO can install APKs via `PackageInstaller` without a confirmation prompt (helps M6 and Definition of Done #8).
- `setSystemSetting(SCREEN_OFF_TIMEOUT)` without `WRITE_SETTINGS`; `setStatusBarDisabled(true)`.

**What it costs:** an adb step (USB debugging + a computer) during setup. Removal needs either an in-app "Release device owner" button (`clearDeviceOwnerApp`) or a factory reset; adb `dpm remove-active-admin` only works for test-only APKs. Accounts can't be added while Margin is DO unless we allow it. **Boox risk, Unknown:** whether Onyx's ROM keeps DevicePolicyManager device-owner provisioning working (some vendor ROMs break it), and whether lock-task hides Onyx's own navball and gesture layer, which is drawn by a system app. Tests B1–B4.

### Plan C: Settings panel (fallback only)

`Settings.Panel.ACTION_WIFI` (API 29+) shows the system Wi-Fi panel as a bottom sheet over the app. No permissions. **Unknown (Boox):** whether Onyx's Settings implements the panel; vendor builds sometimes drop it and the intent either does nothing or opens full Settings. Test C1. Per CLAUDE.md, we don't fall back to this silently.

### Variant worth noting: `WifiNetworkSuggestion`

Works at targetSdk ≥ 29 with no special rights: the app suggests SSID+password and Android connects when in range, after a one-time "allow suggestions" notification. Can't toggle Wi-Fi, force an immediate switch, or list networks. Not enough for the Wi-Fi screen alone, but a useful supplement under Plan B-less builds.

### Recommendation

**Plan A as the default, Plan B as an opt-in "Dedicated device mode"**, both pending the §9 device tests.

- Plan A covers every Wi-Fi task a reader actually does (on/off, pick network, enter password, see connection) with no adb, which matches "never leave the app" for a normal setup. Its caveats (can't list or forget Boox-saved networks, needs the Location toggle) are acceptable; the Wi-Fi page explains the Location one.
- Plan B is the only way to get true kiosk behaviour (no notification shade, no Boox launcher escape) and silent updates. Its adb step makes it unsuitable as the default, but it's the right choice for Prannoy's own device. Margin's code should support both: try the call, and if it fails because we're neither legacy-target nor DO, say so.
- If test A1 fails (Onyx removed the legacy exemption), Plan B becomes the only in-app option. Stop and report before building the Wi-Fi UI, as CLAUDE.md says.

---

## 3. Frontlight and warmth

**Confirmed (code):** the launcher already maps the Go Color 7 Gen II to `OnyxAdbLightsController` (brightness + warmth), and KOReader's frontlight widget drives it. Margin's light panel reuses KOReader's `Device.powerd` API. No new Android work. Verify on device that warmth range and steps feel right (test L1).

---

## 4. Sleep timeout

**Confirmed (code):** already implemented in `Timeout.kt` behind `WRITE_SETTINGS`, with KOReader's own 2–45 min clamp. It sets the system timeout while KOReader is in the foreground and restores the previous value on pause. Margin needs (a) the `WRITE_SETTINGS` grant in Settings, Device setup, (b) its own UI over `android.timeout.set()`. Note the restore-on-pause behaviour: once Margin is the home app it is effectively always in the foreground, so this is fine. **Unknown (Boox):** whether Onyx's own power manager (Settings → Power → "Auto sleep") overrides `SCREEN_OFF_TIMEOUT`. Test S1.

## 5. Battery, storage

Read-only and already plumbed: KOReader reads battery via the launcher's `getBatteryLevel` / charging state, and storage via `statvfs` on the data path. No permissions beyond what's already declared.

## 6. Status bar / notification shade

Immersive fullscreen (`SYSTEM_UI_FLAG_IMMERSIVE_STICKY` / `WindowInsetsController`) is already how KOReader runs. A swipe from the edge still reveals the shade temporarily. Fully blocking it needs lock-task mode (Plan B). **Unknown (Boox):** Onyx's own top-edge gestures and navball are separate from Android's status bar; they must be turned off in Boox settings either way (Settings, Device setup).

---

## 7. Sleep screen image

**Finding: no public API. Not achievable from KOReader code today; needs device investigation.**

- **Confirmed (code):** KOReader on Android has no screensaver: `frontend/device/android/device.lua` sets `canSuspend = no`; Android, not the app, owns suspend. The launcher has no screensaver code.
- **Expected (AOSP):** Android has no API for an e-ink "sleep image". The lock-screen wallpaper (`WallpaperManager.setBitmap(..., FLAG_LOCK)`, needs `SET_WALLPAPER`) is a normal permission and would work **if** Boox draws its sleep screen from the lock wallpaper. Unlikely, but cheap to test.
- **Unknown (Boox):** Boox OS has its own "sleep screen / power-off screen" picker in its settings and stores the chosen image somewhere on internal storage. If that's a plain file path (for example under `/sdcard/` or the Onyx settings provider), Margin could overwrite it with the current cover (we have `MANAGE_EXTERNAL_STORAGE`). If it's in a private app directory or a system setting we can't write, it's not possible without root.

Plan: run tests Z1–Z4 in §9. If none gives a writable hook, CLAUDE.md says document it and leave Boox's setting alone. One fallback to consider then: Boox's sleep screen option for "show nothing / keep current screen" (if the firmware offers it), with Margin drawing the cover full-screen just before the timeout fires. That only works for timeout-sleep, not the power button, because the power key isn't delivered to apps.

---

## 8. HOME intent and default launcher

**Manifest change (launcher fork, Confirmed feasible):** add to `.MainActivity`:

```xml
<intent-filter>
    <action android:name="android.intent.action.MAIN" />
    <category android:name="android.intent.category.HOME" />
    <category android:name="android.intent.category.DEFAULT" />
</intent-filter>
```

`launchMode="singleInstance"` already means pressing Home while Margin runs delivers `onNewIntent`, not a second instance. Margin's Lua shell then decides between Home and the open book (CLAUDE.md §7).

**Becoming the default home app, in order of preference:**

1. `RoleManager.createRequestRoleIntent(RoleManager.ROLE_HOME)` (API 29+): the system's own "set as default home app" dialog, in-app. **Unknown (Boox):** whether Onyx kept the role UI.
2. `Settings.ACTION_HOME_SETTINGS` deep link. **Unknown (Boox):** often hidden in Boox Settings.
3. adb, once: `adb shell cmd package set-home-activity xyz.thakore.potato/org.koreader.launcher.MainActivity`.
4. Plan B: `addPersistentPreferredActivity`, which forces it.

**Unknown (Boox), the big one:** whether Boox's physical/navball "Home" action launches the *default* home activity or hard-codes Onyx's launcher (`com.onyx` package). Reports from other Boox models conflict, so test H1–H3.

---

## 9. On-device test script (for Prannoy, before M1)

Do this with a **debug test APK** I'll build in M1 (a tiny "Margin probe" screen with buttons for each call). Some tests only need adb and can be run today. USB debugging on: Boox Settings → About → tap version 7×, then Developer options → USB debugging.

**Information to collect first (adb only, run now):**

```sh
adb shell getprop ro.product.model ; adb shell getprop ro.build.version.release ; adb shell getprop ro.build.display.id
adb shell dumpsys account | head -20                       # B: any accounts? (blocks device owner)
adb shell cmd role get-role-holders android.app.role.HOME  # H: current home role holder
adb shell pm query-activities -a android.intent.action.MAIN -c android.intent.category.HOME
adb shell settings list system | grep -i -E 'sleep|screensaver|standby|timeout'
adb shell settings list secure | grep -i -E 'sleep|screensaver|standby'
adb shell settings list global | grep -i -E 'sleep|screensaver|standby'
adb shell 'ls -la /sdcard/ /sdcard/Pictures 2>/dev/null' | grep -i -E 'screen|sleep|saver|standby|wallpaper'
```

Paste the output back to me.

**Probe-APK tests (M1, ~15 minutes):**

| # | Test | Pass means |
| --- | --- | --- |
| A1 | Probe built with `targetSdk 28`: tap "Wi-Fi off", then "Wi-Fi on" | Plan A toggling works on Boox |
| A2 | Tap "Scan" (after granting location, Location toggle on) | List of SSIDs appears |
| A3 | Pick a network, enter password, "Connect" | Connects; `getConnectionInfo` shows the SSID |
| A4 | "Forget" the network added in A3 | Removed |
| B1 | Factory-reset or account-free device: `adb shell dpm set-device-owner …` | Prints "Success: Device owner set" |
| B2 | With DO, probe built with `targetSdk 30`: repeat A1–A3 | Plan B Wi-Fi works |
| B3 | "Start kiosk": swipe from top, press Home, try navball | Shade blocked; Home/navball stay in Margin |
| B4 | "Release device owner" | DO cleared without factory reset |
| C1 | "Open Wi-Fi panel" | Bottom sheet appears over the app (not full Settings) |
| H1 | Install probe with HOME filter, tap "Request home role" | System dialog; probe becomes default |
| H2 | Press Home from Boox Settings and from another app | Probe opens, not the Boox launcher |
| H3 | Reboot | Probe opens at boot |
| S1 | Set timeout to 2 min in probe; wait | Screen sleeps after 2 min, not at Boox's own setting |
| L1 | Move brightness and warmth sliders | Light changes smoothly |
| Z1 | "Set lock wallpaper" to a test image; sleep the device | Does the sleep screen show it? |
| Z2 | In Boox Settings, set a custom sleep image; then re-run the `ls` / `settings list` commands above | Reveals where Boox stores it |
| Z3 | If Z2 found a file path: probe overwrites that file; sleep | Sleep screen shows the new image |
| Z4 | Check whether Boox offers "no sleep image / keep current screen" | Enables the fallback in §7 |

Results go into this file under a "Device results" heading, and the Wi-Fi recommendation gets confirmed or changed before M4.

## "App isn't responding"

Android offers to close an app that leaves a touch unread for five seconds. Potato talks to BookOrbit on the thread that also reads touches, so a long sync or a server out of reach could cause it (seen in the emulator in 2 of 4 random-tap runs, 2026-12-29, margin.56; the traces don't prove this cause).

- Between requests, `apps/margin/taps.lua` reads the waiting touches and keeps them for the event loop.
- Before the first request, and after 30 seconds without an answer, `Transport.knock` tries to connect for at most 4 seconds.
- Not covered: one request that the server takes over five seconds to answer, or a slow name lookup, while someone taps. The full answer is to do the requests in another process.
