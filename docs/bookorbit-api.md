# BookOrbit API, as Margin will use it

Status: **checked against a running BookOrbit v3.13.0** on 2026-12-22 (built from the public source at tag `v3.13.0`, local throwaway database, 32 demo books). Every route Potato's service modules call was exercised by those modules and answered as described, except where a line says otherwise. Items marked **[CHECKED]** were settled from source in M1. The owner's own server was not contacted.

What the live run corrected:

- `files[].role` is `primary` for the main file and `content` only for a book's other formats. Potato accepted only `content`, so **every download would have failed** on a real server. Fixed in `delivery.lua`; the mock now sends `primary`.
- KOReader-surface `POST` routes answer `201`, not `200` (the client accepts any 2xx).
- `GET /koreader/plugin/version` answers `pluginVersion: "unknown"` for Potato's version string, and `serverVersion` has a leading `v`. The capability list is unaffected.
- `POST /book-requests/:id/dismiss` answers the updated request, not `204`.
- `match-check` matches are `{hash, bookId, bookFileId}`; `positionCompatible` was not sent for ordinary EPUBs.
- `summary.mine` counts the caller's running requests; `mineTotal` counts all that aren't hidden.

Not exercised live: results from real metadata sites (the test server had no internet), applying a highlight made on the web, the `Retry-After` path.

## Sources

| Source | Revision read | What it gave us |
| --- | --- | --- |
| `bookorbit/bookorbit` server (`server/src/modules/*`), shared types (`packages/types/src/*`) and `docs/API_KEYS.md` | `652e5ce` (2026-12-18); latest release tag `v3.13.0` | Routes, guards, request DTOs, response types |
| Official KOReader plugin, `bookorbit/bookorbit` → `koreader-plugin/bookorbit.koplugin` | plugin `2.6.3`, same commit | What a KOReader client actually sends, and in what order |
| `komadorirobin/library-sync.koplugin` | `e3ed3eb` (2026-12-17) | OPDS-based delivery and file organisation |
| Prannoy's plugin (uploaded 2026-12-18) | official plugin `2.6.0` | Identical, file for file, to the official plugin at BookOrbit commit `4814865` (2026-12-05), plus BookOrbit's generated `bookorbit_provision.lua` (server URL and KOReader login, kept out of the repo). No custom behaviour to port. |

Prannoy's server runs **3.13.x** (confirmed 2026-12-18), so this matches. The plugin calls `GET /koreader/plugin/version` and gates features on the returned `capabilities` list; Margin should do the same (see §3.9).

---

## 1. The big finding: two credentials, not one

CLAUDE.md assumes a single BookOrbit **API key**. The server actually has three authentication schemes, and the KOReader sync surface does **not** accept API keys.

| Surface | Path prefix | Auth | Accepts API key? |
| --- | --- | --- | --- |
| General REST API (requests, metadata search, account, `auth/me`) | `/api/v1/...` | `Authorization: Bearer <JWT or bok_ key>` or `X-Api-Key: bok_...` | **Yes** |
| KOReader sync and catalogue (progress, highlights, reading sessions, status/rating, catalogue, downloads) | `/api/v1/koreader/...` (routes marked `@Public() @UseGuards(KoreaderAuthGuard)`) | `x-auth-user: <koreader username>` + `x-auth-key: <md5(password) hex>` | **No.** `KoreaderAuthGuard` only reads `x-auth-user` / `x-auth-key` |
| OPDS (used by library-sync) | `/api/v1/opds/...` | HTTP Basic with a separate *OPDS user* | No |

So everything Margin needs for **reading** (progress, highlights, sessions, catalogue, downloads) lives behind KOReader sync credentials, and **requests** live behind the general API.

### Decision (2026-12-22): one BookOrbit login gets both

Replaces the 2026-12-18 decision to ask for the API key and the sync login separately. The reader types the address, their BookOrbit username and password; `account.lua` does the rest. Contract **read in BookOrbit's source at tag v3.13.0 and exercised against the mock server only; not yet run against a real server.**

| Step | Request | Notes |
| --- | --- | --- |
| 1 | `GET /health`, then `GET /auth/login-options` (public) | `passwordLoginEnabled: false` stops here. A 404 is ignored |
| 2 | `POST /auth/login` (public) `{username, password, clientKind: "native", deviceLabel}` | `{accessToken, refreshToken, sessionId, user}`. `user.permissions` is `["*"]` for a superuser. `native` returns the refresh token in the body instead of a cookie; without it, it can't be logged out this way. Limit: 5 a minute |
| 3 | `POST /api-keys` (session) `{name, access: "write", expiresInDays: null, permissions[]}` | `{key: {id, ...}, token}`. Needs the `api_keys` permission. `null` means no expiry; leaving it out means the default lifetime. Asking for a permission the account lacks is a 400, so only those it has are sent |
| 4 | `GET /koreader/credentials` (session or key, `koreader_sync`) | No sync login: an empty answer, not a 404 |
| 5a | None: `POST /koreader/credentials {username, password}` | Username 3 to 100 characters and unique on the server; 409 `Username already taken`. The password is random, and only its md5 is kept |
| 5b | One exists: `GET /koreader/plugin-package?origin=<server>` (session or key, `koreader_sync`) | A zip; `bookorbit.koplugin/bookorbit_provision.lua` holds `server_url`, `username`, `userkey` (md5 of the password). Matched as text, never run |
| 6 | `POST /auth/logout {refreshToken}` (public) | Always, also after a failure |

Session routes take `Authorization: Bearer <accessToken>`. `/api-keys` refuses API keys (`API_KEY_ROUTE_FORBIDDEN`); steps 4 and 5 accept them, so signing in with only an API key works too. Potato never changes an existing sync login, so other devices stay signed in. The password and the session are never stored.

What can go wrong:

| Answer | `err.reason` |
| --- | --- |
| `passwordLoginEnabled: false`, or 403 `password_auth_disabled` | `password_login_off` |
| 401 on login. The same for a wrong password and for an account that only has single sign-on, so the sentence mentions the latter when the server has providers | none, field `password` |
| 401 `account_locked` with `retryAfterSeconds` (only sent when the password was right) | `locked` |
| `user.isDefaultPassword`, or 403 `Password change required` on any session route | `default_password` |
| No `api_keys` permission, 403 `API_KEYS_DISABLED`, 400 `API_KEY_OWNER_NOT_PERMITTED` | `keys_not_allowed` |
| 409 `API_KEY_LIMIT_REACHED` (25 per account), 400 `API_KEY_EXPIRY_EXCEEDS_CAP` (the server limits a key's life) | `key_limit` |
| No `koreader_sync` permission | `no_sync_permission` |
| Package answers 400 (a sync login from before its md5 was kept) or 503 (server without the plugin's files), or can't be read | `need_sync_password` |

A failure after step 3 revokes the new key (`DELETE /api-keys/:id`, session) and restores the previous sign-in on the device. A sync login made in 5a stays: the next attempt finds and uses it. Signing in again leaves the old key in BookOrbit.

**The plugin file.** The same zip, downloaded by the reader from BookOrbit's settings, signs in without an API key. The whole library, downloads, progress, highlights and goals work, because they use the sync login. Book requests, browsing by genre and changing the yearly goal need the API key and answer `not_configured`.

**Plain http** is only used for private addresses (private IP ranges, one-word names, `.local`, `.lan`, `.home.arpa`, and Tailscale names, `.ts.net`, whose traffic is already encrypted). For any other host an `http://` address is refused.

**Not used:** the general `/api/v1` annotation and progress routes, which speak web-reader positions instead of KOReader's xpointers and partial-MD5 hashes.

### Header details

- General API: send exactly one credential. A request carrying both an API key and a session token gets `401` (`API_KEYS.md`). Keys start with `bok_` and are 53 characters long. Keys in query strings are ignored.
- KOReader API: `x-auth-key` may be either `md5(password)` as lowercase hex (what KOReader and the plugin send) or the plaintext password; the server accepts both. Use md5.
- Unauthenticated KOReader failures are rate-limited per IP+username: `429` with `Retry-After`. Honour it.
- `403 Sync is disabled` means the KOReader credential has `syncEnabled=false`.
- The plugin also sends `accept: application/json`, `Content-Type: application/json`, and `Accept-Encoding: identity` on downloads.

### Base URL normalisation (copy the plugin)

User enters `https://books.example.com` (or with `/api/v1`, or `/api/v1/koreader`). Normalise to `https://books.example.com/api/v1`: strip trailing `/`, strip a trailing `/koreader`, then append `/api/v1` if missing. Reject whitespace, `?` and `#`. Redirects are followed manually; the plugin uses `redirect=false` and caps redirects.

---

## 2. Identity: how books are matched

The KOReader surface identifies a book file by KOReader's **partial MD5** (`util.partialMD5`, the same value KOReader stores as `partial_md5_checksum` in the sidecar): MD5 over 1 KiB samples at offsets `1024 << (2*i)` for `i = -1..10`. The server stores this hash per book file; see `docs/KOREADER_HASH_MATCHING.md` upstream.

- `POST /koreader/plugin/match-check` maps hashes to `{bookId, bookFileId}`.
- Unmatched hashes come back in `unmatched` arrays and should be re-checked when `libraryVersion` changes.
- Downloads return `x-bookorbit-file-hash` so the client can record the hash without re-hashing.

Every plugin POST body extends `PluginDeviceDto`:

```json
{ "deviceId": "A-Za-z0-9_- up to 100 chars", "deviceModel": "≤100 chars", "pluginVersion": "≤20 chars", "deviceTime": "YYYY-MM-DD HH:MM:SS (optional)" }
```

Margin should send a stable random `deviceId` (generated once, kept in settings), `deviceModel` = the Boox model string, and `pluginVersion` = something like `margin-<n>` (≤20 chars) **[CHECKED: `pluginVersion` is only used by `GET /koreader/plugin/version`'s self-update gate (`koreader-package.service.ts`): a version below the minimum, or an unparseable one, makes the server answer `pluginVersion: "unknown"`. Margin ignores that field and reads `capabilities`, which are unaffected. Sync routes don't look at it.]**.

Timestamps inside KOReader payloads are **device-local** `YYYY-MM-DD HH:MM:SS` strings (KOReader's own format), not ISO 8601.

---

## 3. Endpoints by feature

All paths are relative to `<server>/api/v1`. "KO auth" means the `x-auth-user` / `x-auth-key` headers; "Key auth" means the API key.

### 3.1 Account and setup

| Method + path | Auth | Purpose |
| --- | --- | --- |
| `GET /health` | none | Reachability check before asking for credentials |
| `GET /auth/me` | Key | Returns `AuthUser {id, username, name, permissions[], authenticationMethod: "api_key", ...}`. Show `name` on success. Check `permissions` includes `koreader_sync` and `book_request_access`. |
| `GET /app-info` | Key **[CHECKED: no `@Public`, so it needs auth; Margin doesn't call it]** | Server version, for diagnostics and capability gating |
| `GET/POST/PATCH /koreader/credentials` | Key or session (needs `koreader_sync`) | The sync login, §1. Potato never sends `PATCH`. Body: `{username (3–100), password (6–128), readAloudDelivery?}`; `PATCH` also takes `syncEnabled`, `hideAudioOnlyBooks`. `GET` returns `{username, syncEnabled, hideAudioOnlyBooks, createdAt}` (never the password). |
| `GET /koreader/users/auth` | KO | kosync-compatible login check; `200` if the KOReader credential works |

### 3.2 Catalogue (Library, Home, Book details)

All KO auth, under `/koreader/plugin/catalog`. Responses carry `Cache-Control: private, max-age=30` unless noted.

| Method + path | Notes |
| --- | --- |
| `GET /root` | Top-level entries (`KoreaderCatalogEntry[]`): libraries, collections, smart-scopes, authors, series, search, recent, all-books, continue-reading |
| `GET /dashboard` | Home and Goals data in one answer, see §3.10. `?section=` swaps the `discover` list for one named section |
| `GET /dashboard/discover` | `{discover: [...]}`: up to 12 random library books, new on every call (`no-store`) |
| `GET /dashboard/sections/:type` | `{section: {type, smartScopeId, books[]}}` for `random`, `recently-added`, `want-to-read`, `up-next-in-series`, `smart-scope` (`no-store`) |
| `GET /sections/:section` | Paged list of entries for a section (`page`, `offset`, `size`, `q`, `sort=name|name_desc|books`, `filter=reading|finished`) |
| `GET /books` | Paged books (`KoreaderCatalogPage<KoreaderCatalogBookListItem>`). Query: `page`, `offset`, `size` (default 20), `sort=title|author|published|recently_added|recently_updated|recently_read|series`, `order=asc|desc`, `q`, `readStatus=unread|reading|finished`, `format`, `ids[]`, `libraryId`, `collectionId`, `smartScopeId`, `author`, `series`, `seriesId`, `buckets` |
| `POST /books/query` | Same as `GET /books` with `excludeIds[]` in the body (`no-store`). Capability `catalogBooksQuery`. |
| `GET /books/:bookId?deviceId=&variant=` | `KoreaderCatalogBookDetail`: description, series, collections, `progress {fileId, percentage, koreaderProgress, updatedAt}`, `files[] {id, format, role (primary or content), sizeBytes, sourceSizeBytes, durationSeconds, downloadUrl, devicePath, fileHash, contentVersion, downloadVariant}`, `genres[]`, `seriesMembers[]`, related sections |
| `GET /books/:bookId/thumbnail` | Cover image; supports `If-None-Match` and returns `ETag` |
| `GET /authors/:authorId/photo` | Same, for author photos |
| `PUT /books/:bookId/read-status` | `{status: unread|want_to_read|reading|on_hold|read|abandoned}` → `{readStatus}` ("mark finished" = `read`) |
| `PUT /books/:bookId/rating` | `{rating: 1–5 | null}` → `{rating}` |
| `GET /manifest` | Bulk enumeration for sync-everything: `cursor`, `size` (default 100), `deviceId`, `variant`, plus the same filters as `/books`. Returns `{items: [{id, title, authors, files[] {id, format, sizeBytes, contentVersion, fileHash, downloadUrl, devicePath}}], hasNext, nextCursor, manifestVersion, restartRequired}`. Capability `catalogBulkManifest`. |

Book list item: `{id, title, authors[], seriesId, seriesName, seriesIndex, progressPercentage, lastReadAt, readStatus, formats[], hasCover, thumbnailUrl, detailUrl, addedAt, updatedAt, finishedOn?}`.

### 3.3 Delivery (downloads)

| Method + path | Auth | Notes |
| --- | --- | --- |
| `GET /koreader/plugin/catalog/files/:fileId/download?variant=&selection=` | KO | The file bytes. Response headers: `x-bookorbit-file-hash` (partial MD5 of the served artifact), `x-bookorbit-artifact`. `variant` is `original` or `audioless_epub` (EPUBs with read-aloud media overlays can be served without audio). Use `files[].sizeBytes` for the connectivity policy's 10 MB Wi-Fi-only threshold. |
| `GET/PUT /koreader/plugin/delivery-settings/:deviceId` | KO | Per-device default for `readAloudDelivery` (`original` / `audioless_epub`, or the credential default). Capability `readAloudDeliverySettings`. |

`files[].devicePath` is the server's suggested relative path on the device, built from the user's file-naming pattern (`GET/PUT /koreader/file-naming-pattern`, per-device override under `/koreader/devices/:deviceId/file-naming-pattern`). Margin can ignore it and use its own layout, but then it has to keep a `bookId ↔ local path ↔ partial MD5` map itself.

**"Fulfilled requests download automatically":** a fulfilled request has `status: "available"` and `matchedBookId` / `targetBookId` set (§3.8). Margin fetches `GET /koreader/plugin/catalog/books/:matchedBookId` and downloads the first readable file. **[CHECKED: every fulfilment path sets `matchedBookId` (the dashboard's "arrived" shelf reads it); `targetBookId` is only the book a new medium joins. Margin prefers `matchedBookId` and falls back to `targetBookId`.]**

**library-sync's approach, for reference:** it walks OPDS (`/api/v1/opds`, `/opds/libraries`, `/opds/collections`, `/opds/smart-scopes`) with HTTP Basic using a separate OPDS user, and uses `POST /api/v1/books/query` with a session JWT from `POST /api/v1/auth/login` for richer metadata. Margin doesn't need OPDS: the KOReader catalogue + manifest cover the same ground with the credential we already have. Behaviours worth porting from library-sync: duplicate detection before download, a manifest-based "don't re-download what's on disk" check, and optional mirror mode (move removed books to a local trash, never delete outright).

### 3.4 Progress

Two layers; the plugin uses both.

**kosync-compatible (snake_case), one book at a time:**

| Method + path | Body / response |
| --- | --- |
| `GET /koreader/syncs/progress/:partialMd5` | `{document, percentage (0–1), progress (xpointer or page string, may be null if positions are incompatible), device, device_id, device_name?, timestamp}`, or empty/404 if unknown |
| `PUT /koreader/syncs/progress` | `{document, percentage, progress, device, device_id, timestamp}` |

**Plugin bulk push (camelCase):**

| Method + path | Body / response |
| --- | --- |
| `POST /koreader/plugin/progress` | `{...device, items: [{hash, percentage (0–1), progress? (≤4000), timestamp? (unix s)}] (1–100)}` → `{results: [{hash, accepted}], unmatched[]}` |

Conflict handling (from the plugin): on book open, `GET` the server's progress; if it's newer and from another device, prompt "Jump / Stay" (Definition of Done #6). The server can also send a **reset** (percentage 0, empty progress) when someone reset reading state on the web; treat it as authoritative. The plugin pushes every N page turns (default 3, debounced, skipped offline), and on close and suspend.

### 3.5 Highlights and notes

The plugin uses a two-phase **exchange** protocol. A plain upload also exists.

**Annotation shape (`KoreaderAnnotationDto`)**:

```json
{ "datetime": "YYYY-MM-DD HH:MM:SS", "datetimeUpdated": "…?", "drawer": "lighten|underscore|strikeout|invert",
  "color": "≤30 chars?", "text": "≤10000?", "note": "≤5000?", "chapter": "≤500?", "pageno": 0,
  "posFormat": "xpointer|pdf", "pos0": "≤4000", "pos1": "≤4000?" }
```

An annotation's identity key is `md5(datetime .. "|" .. pos0)` (`BookOrbitAnnotations.buildKey`).

| Method + path | Purpose |
| --- | --- |
| `POST /koreader/plugin/annotations` | Simple upsert: `{...device, books: [{hash, annotations[] (≥1)}] (1–20)}` |
| `POST /koreader/plugin/annotations/pending` | `{...device, hashes[] (≤500)}` → `{pending: [hash]}`: books with server-side changes waiting for this device. Capability `annotationPendingBooks`. |
| `POST /koreader/plugin/annotations/exchange` | `{...device, books: [{hash, keys: [{k, dt}] (≤5000), keysComplete, sidecarState?, changes: KoreaderAnnotationDto[] (≤50)}] (1–20)}` → `{results: [{hash, bookId, applied, toApply: {add[], edit[], delete[]}, more, skippedNoPosition}], unmatched[], positionIncompatible[]}`. `keys` is the device's full key list so the server can detect deletions; `changes` are device-side adds and edits. |
| `POST /koreader/plugin/annotations/exchange-ack` | After applying `toApply` locally: `{...device, books: [{hash, applied: [{serverId, version, status: applied|failed, verified?, corrected?, pos0?, pos1?, pageno?, datetimeUpdated?}], deleted: [{serverId, status}]}]}` → `{results: [{hash, acked}], unmatched[]}` |

`toApply.add[]` entries carry `{serverId, version, datetime, datetimeUpdated, drawer, color, text, note, chapter, posFormat, pos0, pos1, pageno}`: highlights made on the web or iOS, already converted to KOReader positions by the server. Loop while `more` is true.

Bookmarks (dog-ears) use a parallel protocol: `POST /koreader/plugin/bookmarks/exchange` and `/bookmarks/exchange-ack`. Capability `bookmarkSync`. Payload shape in `koreader-bookmark-exchange.dto.ts`; same pattern.

### 3.6 Reading sessions (statistics)

BookOrbit builds reading sessions server-side from KOReader's **per-page time events**; the client doesn't create sessions.

| Method + path | Body / response |
| --- | --- |
| `POST /koreader/plugin/page-stats` | `{...device, books: [{hash, bookFileId?, events: [{page, startTime (unix s), durationSeconds (0–86400), totalPages}] (≥1)}] (1–50)}` → `{results: [{hash, accepted, duplicates, watermark}], unmatched[]}` |
| `POST /koreader/plugin/sweeps` | End-of-full-sync marker: `{...device, booksMatched, pageStatsUploaded, annotationsUpserted}` → `{ok, lastSweepAt, libraryVersion}` |

The events are exactly the rows of KOReader's statistics plugin `page_stat_data` table. Margin keeps KOReader's statistics module, so it uploads rows after the last acknowledged `watermark`, in batches of 500 events like the plugin. Re-sends are deduplicated server-side. "Progress-only kosync requests do not create reading-time sessions."

### 3.7 Status, rating, review

| Method + path | Body / response |
| --- | --- |
| `POST /koreader/plugin/book-states` | `{...device, books: [{hash, status?: reading|complete|abandoned, statusModified?: YYYY-MM-DD, rating?: 1–5|null, ratingCleared?, reviewNote?, reviewCleared?, reviewModified?}] (1–200)}` → per-book `{statusApplied, status, statusSet, statusUpdatedAt, ratingApplied, rating, ...}` |

Conflicts use calendar dates; a same-day tie keeps the server's value.

### 3.8 Requests

All Key auth. Controller `book-requests` requires permission `book_request_access`. Someone with more rights also uses `/admin/book-requests` or `/book-request-fulfilment`, below. The server's own set-up (sources, download clients, automatic rules: everything under `manage_app_settings`) is out of scope by policy.

**Search (step 1: find a book to request):**

`GET /metadata-fetch/stream?title=&author=&isbn=&mediaKind=ebook` is a **Server-Sent Events** stream: one `message` event per candidate, plus provider-status events. This is what the web request form uses. Candidate fields (`MetadataCandidate`): `provider, providerId, title, subtitle, authors[], description, publisher, publishedYear, language, pageCount, isbn10, isbn13, seriesName, seriesIndex (text, like "2" or "1.5"), genres[], coverUrl, sourceUrl`. A title search doesn't match author names; `author` alone is a search of its own. **[CHECKED: `metadata-fetch.controller.ts` puts no `@RequirePermission` on `stream` and `providers` (only `providers/runtime` has one), so any authenticated key works; the providers it fans out to are whatever the server enables. LuaSocket has no SSE client: Margin needs a small line-based SSE reader with a read timeout, or a non-streaming alternative. `GET /metadata-fetch/lookup?provider=&id=` returns a single candidate.]**

**Check availability before offering "Request":**

`POST /book-requests/availability` with `{items: [{title, author?, isbn13?, mediaKind, providerKey?, providerId?}]}` → per item `{ownedBookId, existingRequestId, existingRequestStatus, alreadySubscribed}`. If `ownedBookId` is set, show "In library" instead of "Request". At most 50 items. It is a `POST`, so a read-only key is refused (`API_KEY_READ_ONLY`).

**Submit:**

`POST /book-requests`:

```json
{ "mediaKind": "ebook", "title": "…", "subtitle": "…?", "authors": ["…"], "seriesName": "…?", "seriesIndex": 1,
  "isbn10": "…?", "isbn13": "…?", "publishedYear": 2020, "language": "en", "coverUrl": "https://…",
  "providerKey": "…", "providerId": "…",
  "metadataSources": [{"providerKey": "…", "providerId": "…", "providerLabel": "…", "isbn10": null, "isbn13": "…"}],
  "preferredFormats": ["epub"], "note": "≤2000?" }
```

→ `{request: BookRequestItem, subscribed: boolean}`. `subscribed: true` means someone had already requested it and you were attached to that request. Don't send `userId`. `selfServe: true` only with `book_request_self_fulfill`: approved at once, needs a library (`SUBMIT_DESTINATION_REQUIRED`), at most ten unfinished (`403 SUBMIT_SELF_SERVE_LIMIT`), and cancelled after six hours without a copy chosen. Unknown fields are refused, and `seriesIndex` must be a whole number. `language` is a strict filter on what BookOrbit may fetch: send the reader's choice, never just the edition's.

**List and status (the Requests screen):**

- `GET /book-requests?page=&limit=&status=&mediaKind=&sortBy=createdAt&sortDir=desc&includeDismissed=false` → `{items: BookRequestItem[], total}`
- `GET /book-requests/:id` → `BookRequestItem`
- `GET /book-requests/summary` → `{pending, active, mine, mineTotal, allTotal}`
- `POST /book-requests/:id/cancel` `{deleteFiles: false}`: only for the person who asked, and it cancels for everyone who joined. Someone who joined gets `403 BOOK_REQUEST_ACTION_FORBIDDEN`.
- `DELETE /book-requests/:id/subscription` → `204`: leave a request you joined.
- `POST /book-requests/:id/dismiss`: hide a settled request.
- `GET /user-preferences/book-requests` → `defaultLanguage` among others.

`BookRequestItem` (relevant fields): `id, title, authors[], coverUrl, mediaKind, status, statusReason, failureCode, decisionNote, decidedAt, matchedBookId, targetBookId, download {…} | null, createdAt, updatedAt`.

**What the reader sees** (`Requests.describe`; these words replace the four states in CLAUDE.md):

| BookOrbit `status` | Potato |
| --- | --- |
| `pending` | Waiting |
| `approved` | Approved, or Choose a copy for those who may |
| `searching`, `grabbed`, `downloading`, `importing` | On its way |
| `needs_review` | Being checked |
| `available` | Ready; downloads by itself via `matchedBookId`, or says the account can't open it |
| `rejected` | Declined, with `decisionNote` |
| `failed` | Couldn't get it, with a plain sentence for `failureCode` |
| `cancelled` | not listed |

`statusReason` is written for the administrator and is never shown.

**Rights.** `GET /auth/me` returns the key's effective `permissions` and `isSuperuser`; Potato reads it at sign-in and at every sync (`Requests:setRights`). `manage_book_requests` approves and handles anyone's request through `/admin/book-requests`. `book_request_self_fulfill` handles one's own through `/book-request-fulfilment`, which has the same routes except the queue, approve and reject. A key has a permission only when it was ticked for the key *and* its owner has it. The wrong base answers `403 Missing permission: …`.

| Route, under either base | Answer |
| --- | --- |
| `GET ?view=needs_action&selfServe=false&sortBy=createdAt&sortDir=asc` (approvers) | `{items, total}`: pending, approved, needs review and failed requests |
| `POST /:id/approve` `{targetLibraryId}` (approvers) | The request. No library anywhere: `400 BOOK_REQUEST_DESTINATION_REQUIRED`. Not pending any more: `400 BOOK_REQUEST_NOT_PENDING` |
| `POST /:id/reject` `{decisionNote}` (approvers) | The request |
| `GET /:id/releases?refresh=true` | Searches the sources, up to a minute. Below |
| `POST /:id/releases/search` `{title, isbn: null}` | The same for another title. `isbn: null` matters: otherwise the request's ISBN still leads. The plain `GET` repeats this list for three minutes, so Potato always sends `refresh=true` |
| `POST /:id/grab` `{indexerId, releaseGuid}` | The request, `grabbed`. Refused: `GRAB_RELEASE_REFUSED`, `GRAB_SOURCE_REFUSED`, `GRAB_SOURCE_UNAVAILABLE`, `GRAB_VIP_REQUIRED`, `GRAB_CLIENT_REFUSED`, `GRAB_CLIENT_UNAVAILABLE`; the request stays as it was. In a state that can't take one: a `400` without a code |
| `GET /:id/attempts` | What was tried, newest first: `indexerId, indexerName, releaseTitle, status, errorMessage`. No release id, so Potato matches by source and title |
| `GET /:id/review` | `{bookDockFileId, canFile, heldOnRequest, verification: {score, threshold, passed, reason, rows: [{field, requested, imported, verdict}]}, files, edition}`. `bookDockFileId` is null when the file is gone. `passed` can be true: a file is also held when its name is already taken in the library |
| `POST /:id/force-file` | The request, `available`. If the file still can't be placed: a `400` without a code, and the request stays in review |
| `POST /:id/discard-import` | The request, `failed`; another copy can be chosen |

`GET /libraries` lists the ones the account can open (`id, name, readOnly`); `GET /book-requests/default-destinations` → `{ebook: {libraryId, libraryName, folderId}, audiobook: …}`, ids null without a default.

**A found release** (`ReleaseCandidateItem`), checked again on 2026-12-22 in the 3.13.0 source and on a throwaway server with a made-up source. All fields are always present; "null" is what they hold when the source is silent.

| Field | Holds | Null, empty or odd |
| --- | --- | --- |
| `indexerId`, `indexerName` | The source, by the name its administrator gave it (1 to 100 characters) | never null |
| `format` | One format, lower case: the first of `formats` | null when neither the source nor the title names one |
| `formats` | **Every** format the release claims, the request's preferred ones first. What the source states wins; otherwise words in the title (`[ENG / MOBI EPUB AZW3]` gave all three) | `[]` when unknown. Several formats usually mean one book in several files |
| `sizeBytes` | The whole release, extras and other formats included | null when not stated, and `0` from some sources: treat both as not stated |
| `language` | As the source wrote it: `en`, `ENG`, `English`; else read from the title | null is common. A language that differs from the request's never gets this far |
| `fileCount` | Book files if the source lists them, else all files | null is common. The exact number is only known from `POST /:id/releases/inspect` (`units`: the separate books inside) |
| `seeders`, `leechers`, `grabs` | People sharing, fetching, and finished downloads | null when not stated, which is not zero. Zero sharing is filtered out |
| `score`, `reasons[{code, points, detail?}]` | 0 to 100, best first in the list. `detail` is missing, not null, when there is none | |
| `tier`, `tierName`, `profileMismatch` | The server's quality tier | null without tiers |
| `vipOnly`, `freeleech`, `alreadyGrabbed`, `dramatized` | Flags; `alreadyGrabbed` is about the server's account at the source, not about this request | false when not stated |
| `abridged` | true, false | null when not stated |
| `narrators`, `series`, `audio`, `publishedAt`, `infoUrl`, `hasCover`, `guid`, `title` | Details | empty or null, except `guid` and `title` |

There is no field for the edition: it can only be read in the release's own title. How a release arrives (`delivery`: torrent, usenet or file) belongs to the source, in the answer's `indexers[]`, next to `ok`, `failure`, `count` and `filtered`. The web page's row shows: score; title; delivery, source; "Best match" and the flags; all formats, language, file count, size, people sharing, downloads, date. What every row has in common it says once above the list.

`score` rises with the format the request prefers (12 points instead of 6), and Potato's requests prefer EPUB, so an EPUB now stands 6 points above an equal PDF.

**Change notifications:** the server pushes `book-requests:changed` and `book-requests:progress` over Socket.IO (API key accepted as `auth.token`). Margin shouldn't hold a socket open on e-ink; poll `GET /book-requests?updated…` on the §8 sync triggers instead. **[CHECKED: there is no `updatedSince` filter in `ListBookRequestsDto`; Margin polls page 1 sorted by `createdAt desc` and compares `status`/`updatedAt` with the last poll (`requests.lua`).]**

**Mirroring the iOS app:** the iOS app is closed source, so its exact flow couldn't be read. The web flow above (search → availability → submit with `metadataSources` → list with statuses) uses the same public endpoints. Prannoy should confirm on his phone that iOS shows similar states and offers the same "In your library" short-circuit.

### 3.9 Capabilities and versioning

`GET /koreader/plugin/version` (KO auth, headers `x-bookorbit-device-id`, `x-bookorbit-plugin-version`) → `{pluginVersion, serverVersion, capabilities[]}`. Capabilities in `v3.13.0`: `catalogBulkManifest, catalogDashboardSections, bookmarkSync, readAloudDeliveryVariants, readAloudDeliverySettings, catalogListsV2, catalogPublishedSort, sidecarState, annotationPendingBooks, catalogBooksQuery`. Margin should refuse to sync, with a clear "Update BookOrbit" message, if the core ones it relies on are missing. `GET /koreader/plugin/package` serves the official plugin zip; Margin ignores it.

### 3.10 Home, Goals and Store data

Captured from the live server. "KO" is the sync login, "Key" the API key.

**One call covers Home and Goals:** `GET /koreader/plugin/catalog/dashboard` (KO):

```json
{ "displayName": "Local Admin", "username": "admin", "totalBooks": 32,
  "browseCounts": {"inProgress": 3, "libraries": 1, "authors": 22, "series": 0, "collections": 0, "smartScopes": 0},
  "continueReading": ["book list items, at most a handful, latest first"], "discover": ["12 random books"],
  "readingGoal": {"goalBooks": null, "completedBooks": 4, "year": 2026},
  "readingStreak": {"currentStreak": 5, "longestStreak": 5, "lastSevenDays": [false, false, true, true, true, true, true]},
  "readingYear": {"startDate": "2025-12-17", "minutes": ["371 whole numbers, one per day, the last is today"]},
  "finishedThisYear": ["book list items plus finishedOn: YYYY-MM-DD"],
  "achievements": {"earned": 6, "total": 87,
    "next": {"key": "seasonal_reader", "groupKey": null, "name": "Four Seasons", "description": "…", "rarity": "epic",
             "iconName": "sun", "threshold": 4, "currentProgress": 3, "awardedAt": null},
    "latest": {"name": "Standing Ovation", "awardedAt": "2026-12-22T06:25:56.254Z", "threshold": null, "currentProgress": null}},
  "highlightOfTheDay": null, "yearAgo": null }
```

- `achievements` is `null` when the reader turned them off. `next` and `latest` can each be `null`.
- Days are cut in the time zone stored in the reader's BookOrbit account settings, UTC if none. A day counts for the streak with any reading at all, so BookOrbit's streak does not depend on a minutes goal.
- `readingYear` covers more than the calendar year; count only dates in the current year.

**Yearly goal.** Read from `readingGoal.goalBooks`. Write with `PATCH /users/me/settings` (Key, needs a **write** key, no extra permission): `{"settings": {"dashboardConfig": {"readingGoal": 24}}}`. **The server replaces `dashboardConfig` as a whole**: sending only `readingGoal` was seen to erase the reader's web dashboard widgets and library choice. Always read `settings.dashboardConfig` from `GET /auth/me` first, change `readingGoal` in it, and send all of it. `"readingGoal": null` clears the goal.

**Daily minutes goal.** BookOrbit has none. It is a setting on the device.

**Genres** (Key; a read-only key is enough, no permission needed; the KO login gets `401`):

- `GET /genres?page=0&size=200&sort=bookCount&order=desc` → `{items: [{id, name, bookCount, readCount, readingCount, libraryCount, lastAddedAt, coverBookIds[]}], total, page, size, totals}`. Pages start at **0**, `size` ≤ 200, `sort` is `name`, `bookCount`, `readProgress`, `libraryCount` or `lastAddedAt`.
- `POST /genres/:id/books/query` `{"sort": [{"field": "addedAt", "dir": "desc"}], "pagination": {"page": 0, "size": 200}}` → `{items: [book cards], total, page, size}`. Book cards are not catalogue list items; Potato uses only their `id`.

**Discover** is `GET …/catalog/dashboard/discover` (KO): a random dozen from the reader's own library, nothing external. (A separate `/discover` module exists on BookOrbit's `master` after 3.13.0. It isn't in 3.13.0 and Potato doesn't use it.)

**Uploads** (Key): `GET /uploads/capabilities` → `{maxFileSizeBytes, chunkSizeBytes, supportedFormats[], canUploadToLibrary, canUseBookDock, libraries: [{id, name, allowedFormats, folders}]}`. Uploading needs the `library_upload` permission on the key: `POST /libraries/:id/upload` (multipart), or a chunked session under `/uploads`. There is no list of past uploads for a client to show. With the key setup asks for, `canUploadToLibrary` is `false` and `libraries` is empty.

**Lists.** `GET …/sections/collections` and `/sections/series` (KO), then `/books?collectionId=` or `?seriesId=`.

**Time left in a book** isn't in the KOReader catalogue. `POST /dashboard/widgets/batch` `{"widgets": ["currently-reading"]}` (write key) carries `secondsLeft` per book at the reader's pace. Chapter names aren't offered by either; they come from the open book on the device.

**Routes a key can't use.** The single-widget routes (`/dashboard/widgets/reading-goal`, `/reading-streak`, `/currently-reading`, …) and `/user-statistics/activity-*` are reserved for BookOrbit's own iOS and Android apps by attestation and answer `403 API_KEY_ROUTE_FORBIDDEN`. Potato must not try to pass as those apps, and doesn't need to: the dashboard above has the same data.

**How Potato uses it**

| Screen element | Endpoint | Kept until | Offline | When absent |
| --- | --- | --- | --- | --- |
| Greeting name | `GET /auth/me` → `name` (Key), at sign-in; same as `dashboard.displayName` | sign-out | saved name | "Good evening" alone |
| Continue reading | `/books` list items + the device's own record | next sync | works | the hero is left out |
| Chapter, time left | the device's own record from the open book | next reading | works | only the percentage |
| Recently added | `/books?sort=recently_added` index | next sync | works | the shelf is left out |
| Want to read | `readStatus = want_to_read` in the same index | next sync | works | the shelf is left out |
| Streak, seven days, longest | `dashboard.readingStreak` + `readingYear`, merged with this device's own minutes | next sync | today's reading still counts | 0 days, empty week |
| Today, daily goal | `readingYear` last day, or this device's minutes if larger; goal is a device setting (30 min) | next sync / every opening | works | 0 of 30 min |
| Yearly goal | `dashboard.readingGoal` | next sync | last known | "Tap Edit goals…" and the count of books read |
| Edit yearly goal | `GET /auth/me`, `PATCH /users/me/settings` (write key) | — | not saved, says so | with a read-only key: says the key must allow changes |
| Time read | `readingYear.minutes` by month and week | next sync | works | flat baselines |
| Achievements | `dashboard.achievements` | next sync | last known | the section is left out |
| Discover | `/dashboard/discover` (KO) | next sync | last picks | the shelf is left out |
| Genres | `/genres`, `/genres/:id/books/query` (Key) | next sync | last known list | the section is left out |
| Collections, series | `/sections/…`, `/books?…` (KO) | next sync | works | "No lists yet" |
| Requests | §3.8 (Key) | next sync | last known | empty state |
| Uploads | — | — | — | segment left out: no history to show, and uploading needs a permission setup doesn't ask for |

---

## 4. Sync order (from the plugin's coordinator)

The plugin serialises sync jobs with priorities lifecycle (300) > manual (200) > auto (100), coalesces jobs of the same family, and persists an outbox so interrupted work resumes. Order:

- **Book open:** `GET syncs/progress/:hash` → prompt if newer → `annotations/pending` for this hash → `annotations/exchange` (+ ack).
- **Every N page turns:** `POST plugin/progress` (single item).
- **Book close / suspend:** progress, `annotations/exchange`, `book-states`, `page-stats` for this book, all from in-memory state.
- **Manual "Sync now" (sweep):** `match-check` for all local hashes → `page-stats` (batches of 500 events) → `annotations/exchange` → `book-states` → `plugin/progress` → `sweeps`.

This lines up with CLAUDE.md §8. Margin adds request polling and catalogue refresh to the wake / 30-minute triggers.

---

## 5. Open questions and guesses, in one list

1. ~~Credential model~~: decided. One BookOrbit login gets the API key and the sync login (§1). The API key needs `book_request_access` and write access (to file requests).
2. Whether a non-official `pluginVersion` string is accepted everywhere (§2).
3. `matchedBookId` vs `targetBookId` after a request is imported (§3.3).
4. No `updatedSince` on the request list, so polling compares locally (§3.8).
5. Metadata search is SSE only; Margin needs an SSE reader in Lua (§3.8).
6. Exact `/app-info` auth and response shape (§3.1).
7. ~~Server version~~: confirmed 3.13.x. Some DTO fields above are from `master` at `652e5ce`, slightly newer than the release.
8. ~~Prannoy's own plugin~~: received. It's the official plugin 2.6.0 with no changes, so there's nothing extra to port.
