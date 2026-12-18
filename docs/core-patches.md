# Core patches

Every change to an upstream KOReader file (anything outside `frontend/apps/margin/`, `docs/`, and Margin-only CI files) is listed here with its reason, so rebases on `koreader/koreader` stay predictable. See CLAUDE.md §3.

| File | Change | Reason | Since |
| --- | --- | --- | --- |
| *(none yet)* | | | |

Files added by Margin that upstream doesn't have (no rebase conflicts expected):

- `CLAUDE.md`, `docs/*`
- `.github/workflows/margin-android.yml`, `.github/workflows/margin-tests.yml`
- `frontend/apps/margin/`, `tools/margin/` (specs in `tools/margin/spec/`, outside `spec/` so upstream's test runner does not pick them up) (M1: BookOrbit service, its specs, the mock server; no upstream file is modified)
