# Margin BookOrbit service (M1)

One Lua module tree, `frontend/apps/margin/bookorbit/`, rewritten from the official BookOrbit KOReader plugin 2.6.0 (AGPL-3.0, attribution in the file headers where non-trivial logic is ported). It has no UI and no KOReader requires: transport, JSON, MD5, clock, filesystem and secrets are injected, so the specs run under plain busted. API details: `docs/bookorbit-api.md`.

## Layout

| Module | Job |
| --- | --- |
| `service.lua` | Wires everything; `Service.new(deps)`, `setServer`, `setCredentials`, `signOut`, `status`, `schedule` |
| `config.lua`, `url.lua`, `secrets.lua`, `store.lua`, `fs.lua` | Server URL normalisation, device identity, two credentials, JSON state file, filesystem helpers |
| `http.lua`, `transport_luasocket.lua`, `errors.lua`, `json.lua`, `sse.lua` | HTTP client (two auth schemes, same-host redirects, typed errors incl. 401/403/429 + Retry-After, `API_KEY_*`), LuaSocket transport, SSE parser |
| `capabilities.lua`, `auth.lua` | `GET /koreader/plugin/version`; `auth:validateAll()` checks `/auth/me` and `/koreader/users/auth` |
| `catalog.lua`, `delivery.lua` | Dashboard, books, detail, thumbnails (ETag), read status, rating, manifest; resumable ranged download, hash check, bookId/fileId/path/partial-MD5 map, `Delivery.sizeOf(file)` for M5's Wi-Fi rule |
| `goals.lua` | Streak, minutes, yearly goal and achievements: refreshed at the end of a sweep, `summary()` answers offline with this device's own reading added (`local_minutes` dependency); `setYearlyGoal`, `setDailyMinutes` |
| `progress.lua`, `annotations.lua`, `stats.lua`, `states.lua` | kosync progress + bulk + newer-remote decision, highlight exchange/ack/pending, reading sessions, book states |
| `requests.lua` | Metadata search (SSE), availability, submit, list/get/summary, cancel/dismiss, status mapping, `poll()` / `pollAndDeliver()`; approve, decline, copies, choose, review for accounts that may |
| `outbox.lua`, `sync.lua`, `coordinator.lua` | Offline queue with backoff, open/close/sweep orchestration, job priority (lifecycle > manual > auto) |
| `koreader_adapter.lua`, `device_test.lua` | Device-only wiring, opt-in device check (see `docs/m1-device-test.md`) |

## Use

```lua
local svc = require("apps/margin/bookorbit/koreader_adapter").newService({ download_dir = "/sdcard/Books" })
svc:setServer("https://books.example.com")
svc:setCredentials({ api_key = "bok_...", ko_username = "me", ko_password = "..." })  -- password is hashed at once, only md5 is kept
local check = svc.auth:validateAll()   -- check.key.name, check.ok, per-credential errors
```

Calls return `result` or `nil, err`; `err.kind` is one of `auth`, `forbidden`, `rate_limited`, `api_key`, `not_found`, `network`, `timeout`, `server`, `deferred`, ... and `err.transient` says whether to retry. Signing in (`account.lua`) creates a KOReader credential only when there is none; nothing ever resets or PATCHes one, and requests use `/admin/book-requests` or `/book-request-fulfilment` only for accounts with that right (docs/bookorbit-api.md, section 3.8), never the routes that set up sources or download clients.

## Tests

```
sudo apt-get install -y luajit lua-busted lua-cjson lua-socket lua-check python3
git submodule update --init --depth 1 -- base     # only ffi/sha2.lua is used
tools/margin/run-tests.sh unit          # fake transport, no network
tools/margin/run-tests.sh integration   # real LuaSocket transport against the mock server
luacheck --config .luacheckrc frontend/apps/margin tools/margin/spec
```

CI: `.github/workflows/margin-tests.yml`. Mock server: `python3 tools/margin/mock-bookorbit/server.py --port 0` (prints the port; stdlib only). It accepts the API key `bok_` + 49 `a` (a reader; `p` approves requests, `s` chooses copies for their own, `w` both), and the KOReader login `reader` / password `correct horse`; it seeds two tiny generated EPUBs, serves SSE search and ranged downloads, and `POST /__mock/requests/<id>` drives a request's status (`approved`, `available` + `matchedBookId`, ...). `GET /__mock/state` shows what it received.

## Known gaps

- **Secrets are not persisted.** `Secrets.placeholder()` keeps them in memory, so the device asks again after a restart. The Android Keystore-backed store needs a Java/Kotlin bridge in `alkiop/pagepotato-launcher` (M2+). Do not swap in KOReader settings files.
- **Connectivity policy is a hook only.** `ctx.policy.allowDownload{size_bytes,...}` can defer a download (`err.kind == "deferred"`); the >10 MB Wi-Fi rule and metered detection are M5.
- **No UI, no reader integration.** `local_books` (hashes, annotations, statistics events, summaries) is an injected provider; the KOReader-backed one comes with the shell/reader work.
- **Device behaviour untested.** `koreader_adapter.lua` and `device_test.lua` need the KOReader runtime and a real server; the mock server was written from source, not captured from a live BookOrbit.
- Upstream files touched: none (`docs/core-patches.md`).
