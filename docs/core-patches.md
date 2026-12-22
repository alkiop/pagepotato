# Core patches

Every change to an upstream KOReader file (anything outside `frontend/apps/margin/`, `docs/`, and Margin-only CI files) is listed here with its reason, so rebases on `koreader/koreader` stay predictable. See CLAUDE.md §3.

| File | Change | Reason | Since |
| --- | --- | --- | --- |
| `reader.lua` | Start `apps/margin/app` when `hooks.active()` and no file or directory argument was given | The shell replaces the file manager as start screen | M2 |
| `frontend/apps/reader/readerui.lua` | `showFileManager` hands over to `app:onReaderClosed()` when `hooks.active()` | Leaving a book goes to Home | M2 |
| `datastorage.lua` | Android data directory is `/sdcard/potato`, not `/sdcard/koreader` | Never share settings with a stock KOReader on the same device | M4 |
| `frontend/device/android/device.lua` | Launcher event 120 broadcasts `HomePressed` | Lets the shell react to the Home button (CLAUDE.md §7) | M4 |
| `make/android.mk` | `projectName` is `Potato` | App label, and the launcher's own `/sdcard/potato` path | M4 |
| `.gitmodules` | Launcher submodule points at `alkiop/pagepotato-launcher` | Android-side changes, listed in `docs/system-access.md` §1 | M4 |

Files added by Margin that upstream doesn't have (no rebase conflicts expected):

- `CLAUDE.md`, `docs/*`
- `.github/workflows/margin-android.yml`, `.github/workflows/margin-tests.yml`
- `frontend/apps/margin/`, `tools/margin/` (specs in `tools/margin/spec/`, outside `spec/` so upstream's test runner does not pick them up) (M1: BookOrbit service, its specs, the mock server; no upstream file is modified)
