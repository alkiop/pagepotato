# Core patches

Every change to an upstream KOReader file (anything outside `frontend/apps/margin/`, `docs/`, and Margin-only CI files) is listed here with its reason, so rebases on `koreader/koreader` stay predictable. See CLAUDE.md §3.

| File | Change | Reason | Since |
| --- | --- | --- | --- |
| `reader.lua` | Start `apps/margin/app` when `hooks.active()` and no file or directory argument was given | The shell replaces the file manager as start screen | M2 |
| `frontend/apps/reader/readerui.lua` | `showFileManager` hands over to `app:onReaderClosed()` when `hooks.active()` | Leaving a book goes to Home | M2 |
| `frontend/apps/reader/readerui.lua` | `init` calls `hooks.attachReader(self)` after the plugins are registered | Potato's own reader interface replaces the stock menus and dialogs on that instance; no reader module is patched | M3 |
| `frontend/apps/reader/readerui.lua` | "Opening file" is invisible, and the "no reader engine" and "KOReader will exit now" messages are skipped, when `hooks.active()` | A book that can't be opened goes back to Home, which says so in our words | M3 |
| `frontend/pluginloader.lua` | Plugins that `hooks.wantsPlugin()` turns down count as disabled | Only `statistics` runs; the others bring menus, gestures and network traffic | M3 |
| `reader.lua` | No message when color rendering is switched on | First-run notice about KOReader's menus | M3 |
| `datastorage.lua` | Android data directory is `/sdcard/potato`, not `/sdcard/koreader` | Never share settings with a stock KOReader on the same device | M4 |
| `frontend/device/android/device.lua` | On resume, asks the launcher whether Home was pressed and broadcasts `HomePressed` | Lets the shell react to the Home button (CLAUDE.md §7) | M4 |
| `make/android.mk` | `projectName` is `Potato` | App label, and the launcher's own `/sdcard/potato` path | M4 |
| `.gitmodules` | Launcher submodule points at `alkiop/pagepotato-launcher` | Android-side changes, listed in `docs/system-access.md` §1 | M4 |

Files added by Margin that upstream doesn't have (no rebase conflicts expected):

- `CLAUDE.md`, `docs/*`
- `.github/workflows/margin-android.yml`, `.github/workflows/margin-tests.yml`
- `frontend/apps/margin/`, `tools/margin/` (specs in `tools/margin/spec/`, outside `spec/` so upstream's test runner does not pick them up) (M1: BookOrbit service, its specs, the mock server; no upstream file is modified)
