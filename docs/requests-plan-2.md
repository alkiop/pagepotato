# Requests, part two: approving, choosing a copy, scores

Status: **approved and built**, see section 11 for what changed on the way. Written 2026-12-22 against BookOrbit 3.13.0. It covers what [requests-plan.md](requests-plan.md) set aside: approval by hand, the found releases and their scores, and what happens after one is chosen.

Potato still talks only to the reader's own BookOrbit server. It shows what BookOrbit found and sends the person's choice back; BookOrbit does the searching and fetching. Potato never contacts an indexer, tracker or download client, and never adds, configures or suggests one.

**How it was checked.** [live] means seen on a throwaway 3.13.0 built from the `v3.13.0` tag. [source] means read from the code at that tag.

- Users: an ordinary reader, a self-serve user, an approver without admin rights, and an administrator for setup. All calls below used API keys with exactly those rights.
- Release search used a **local stub**: a small BookOrbit indexer plugin written for the test that returned made-up releases of public-domain titles, plus a second one that always timed out. A second stub on `127.0.0.1` stood in for the download client and only reported a percentage. Nothing was contacted or transferred; the "downloaded" files were tiny EPUBs made for the test. The database was not seeded.
- Not seen live: choosing one book out of a pack, uploads, covers of releases, quality tiers, audiobooks, paired requests, the progress socket.

`BR` = `server/src/modules/book-request`, `WEB` = `client/src/features/book-requests`.

---

## 1. Who may do what

| Right (name in BookOrbit) | Permission | Lets a person |
| --- | --- | --- |
| Request books | `book_request_access` | Ask, follow, cancel, hide their own requests |
| Manage book requests | `manage_book_requests` | See everybody's requests, approve, decline, search for and choose a release, check what arrived |
| Download books directly | `book_request_self_fulfill` | Skip approval for their **own** requests and choose the release themselves |
| Auto-approve requests | `book_request_auto_approve` | Have their requests approved on arrival |

The last three also need the first. [source]

**What an API key can do.** Everything in the request area; no request, release or notification route refuses keys. Three conditions: [live unless noted]

- The key itself must include the permission. A key's rights are the ones ticked when it was made, limited to what its owner has now. An approver's key made with only "Request books" gets `403 Missing permission: manage_book_requests`.
- Read access is enough for the queue, and by the code for a plain release list. Approving, a changed search and choosing need read and write; a read-only key gets `403 API_KEY_READ_ONLY`.
- An administrator's key is an ordinary key unless it was made as an admin key, so it also needs "Manage book requests" ticked. [source]

**What a key can't do.** The Jobs page (`/jobs`) refuses all keys: `403 API_KEY_ROUTE_FORBIDDEN`. [live] Server configuration needs `manage_app_settings`, which Potato's key should never have.

**How Potato learns the rights.** `GET /auth/me` returns the key's effective `permissions` and `isSuperuser`. [live] It does not say read-only; sign-in already tests that. Potato reads it at each sync, keeps two answers (may approve, may choose for own requests), and hides everything else. A `403 Missing permission` later clears the stored right and redraws.

---

## 2. Every request-related route

"Key" is what an API key needs: **R** read is enough, **W** write needed, always with the permission in the heading. Potato status: **used**, **missing** (worth adding, with the step in section 9), **no** (not useful on an e-reader, with the reason).

### `/book-requests`: `book_request_access`

| Route | What it does | Key | Potato |
| --- | --- | --- | --- |
| `POST /` | Submit. `selfServe: true` also needs self-serve. Managers may file for someone else (`userId`) | W | used; `selfServe`, `targetLibraryId` missing (step 6) |
| `POST /pairs` | E-book and audiobook together | W | no: Potato requests e-books |
| `GET /` | Own and joined requests. Filters: `status, mediaKind, view, q, selfServe, includeDismissed`, sort, page | R | used |
| `GET /summary` | `{pending, active, mine, mineTotal, allTotal}` | R | no: the queue answers with its own total |
| `GET /view-counts` | Rows per tab: needs action, in progress, finished, closed, hidden | R | no: Potato has no tabs |
| `GET /selection` | Ids for "select all" | R | no: no bulk selection |
| `GET /source-status` | `{configured, enabled}` source counts | R | no: a release list says the same |
| `GET /default-destinations` | Library new requests go to, per kind | R | missing (steps 3, 6) |
| `POST /availability` | In library, already requested | W | used |
| `GET /:id` | One request, with download and percentage | R | in the service, not yet on screen (step 7) |
| `POST /:id/language` | Change the language. Requester, approver or the one fetching it; until available | W | no: ask again in another language |
| `POST /cancel` | Cancel up to 100 | W | no: bulk |
| `POST /:id/cancel` | Cancel one. Requester, approver or the one fetching it | W | used |
| `POST /:id/downloads/:downloadId/cancel` | Stop this download, keep the request (back to `approved`) | W | no: cancelling covers it |
| `POST /leave` | Leave several joined requests | W | no: bulk |
| `DELETE /:id/subscription` | Leave one | W | used |
| `POST /dismiss` | Hide several settled ones | W | no: bulk |
| `POST /:id/dismiss` | Hide one from your own list | W | used |
| `POST /restore`, `POST /:id/restore` | Bring hidden ones back | W | no: there is no hidden list |

### `/admin/book-requests`: `manage_book_requests`

| Route | What it does | Key | Potato |
| --- | --- | --- | --- |
| `GET /` | Everybody's requests, same filters plus `requesterUserId` | R | missing (step 3) |
| `GET /view-counts` | Counts, incl. `awaitingManualPick` (approved ones automation gave up on) | R | no: the list's `total` is enough |
| `GET /selection` | Ids for "select all" | R | no: bulk |
| `GET /requesters` | People, for filtering | R | no: short queue |
| `GET /download-clients` | Names and ids of the server's clients | R | no: BookOrbit picks the right one |
| `GET /:id/releases?refresh=` | Search and list releases, scored | R | missing (step 4) |
| `POST /:id/releases/search` | Same with a changed title, authors, ISBN, language, formats | W | missing, title only (step 4) |
| `POST /:id/releases/inspect` | File list of one release | W | no: choosing one runs the same check |
| `GET /:id/releases/cover` | The source's cover for a release | R | no: the request already names the book |
| `POST /:id/approve` | `{decisionNote, targetLibraryId, targetFolderId}` | W | missing (step 3); note and folder left out |
| `POST /approve` | Approve many: ids only | W | no: one at a time on this screen |
| `POST /:id/reject` | `{decisionNote}` up to 2,000 characters | W | missing (step 3) |
| `POST /reject` | Decline many with one note | W | no: bulk |
| `POST /delete`, `DELETE /:id?deleteFiles=` | Erase settled requests for everyone | W | no: destructive housekeeping |
| `POST /:id/fulfill` | Close with a book already in the library, or a file in the Library Dock | W | no: rare, needs a book picker |
| `GET /:id/review` | What arrived against what was asked | R | missing (step 5) |
| `GET /:id/review/cover` | Cover inside the arrived file | R | no: title and author decide it |
| `POST /:id/force-file` | It is right, file it | W | missing (step 5) |
| `POST /:id/discard-import` | It is wrong, throw it away | W | missing (step 5) |
| `POST /:id/grab` | Fetch one: exactly one of `indexerId`+`releaseGuid`, a magnet link, a torrent file; plus `downloadClientId`, `holdForReview` | W | missing, listed releases only (step 4) |
| `POST /:id/upload/plan`, `POST /:id/upload`, `GET /:id/upload` | Supply the file by hand | W/W/R | no: files don't live on the e-reader |
| `GET /:id/attempts` | Every release tried, with its error | R | missing (step 4), to mark tried ones |
| `GET /:id/seed` | Sharing ratio and time | R | no: server upkeep |
| `POST /:id/downloads/:d/select-unit` | Say which book of a pack to import | W | no: rare; the web page does it |
| `POST /:id/downloads/:d/remove` | Remove a finished item from the client | W | no: server upkeep |

### `/book-request-fulfilment`: `book_request_access` and `book_request_self_fulfill`

The same handlers for a self-serve user's own requests: `download-clients`, `:id/releases`, `releases/search`, `releases/inspect`, `releases/cover`, `grab`, `upload/plan`, `upload` (POST, GET), `attempts`, `seed`, `review`, `review/cover`, `force-file`, `discard-import`, `select-unit`. Same Potato status as in the table above (steps 4 to 6). Approving, declining, closing by hand and removing from the client don't exist here.

An approver without the self-serve right is refused here, and a self-serve user is refused on `/admin/...` and on other people's requests (`You cannot fulfil this book request`). [live] So Potato picks the base path from the right it has: admin first, else this one.

### Server configuration: `manage_app_settings`

Never in Potato: it would turn a reader into a server console, and it is where sources are set up.

| Routes | What |
| --- | --- |
| `GET`, `PUT /admin/book-request-automation` | Automatic picking, minimum score, retries, checking threshold, default libraries, quality tiers |
| `/admin/request-indexers`: list, one, create, change, delete, `adapters`, `:id/test`, `:id/account`, and `plugins` (inspect, install, updates, updates/check, `:type/update`, `…/check`, `…/inspect`, `…/latest`, `:type/auto-update`, delete) | Sources. Installing plugins needs a superuser |
| `/admin/request-indexer-managers`: list, one, create, change, delete, test, sync, `sources/:sourceId` | Tools that manage sources |
| `/admin/download-clients`: list, one, create, change, delete, validate, test, `test-path-mapping`, `reconciliation` (list, adopt, delete) | Download clients |

### Elsewhere in BookOrbit

| Route | Who | Potato |
| --- | --- | --- |
| `GET /metadata-fetch/providers`, `/stream` | Key R | used |
| `GET /metadata-fetch/lookup` | Key R | no: search covers it (`providers/runtime` is for metadata administrators) |
| `GET /user-preferences/book-requests` | Key R | used for the language; `PUT` no: Potato keeps its own |
| `GET /auth/me` | Any key | used at sign-in; rights missing (step 1) |
| `GET /libraries` | Key R, own libraries | missing (step 3) |
| `/notifications`: list, `unread-count`, `read-all`, `:id/read`, delete | `notification_access` | no: the queue and list already say it |
| `/jobs` | Sessions only, keys refused | impossible |
| `GET /audit-log` | `view_audit_log` | no: administrator history |
| `/dashboard/widgets/...` "on its way" | Own requests | no: same data as the list |
| `/uploads` with a request as target | Upload rights | no: as uploads above |
| Socket `/book-requests`: `changed`, `progress` | Key accepted | no: keeps Wi-Fi awake; Potato asks when a screen opens |

There is no comment thread, no route to block a release for good, and no route to pin a source. [source]

---

## 3. Approving by hand

```
GET /admin/book-requests?view=needs_action&selfServe=false&sortBy=createdAt&sortDir=asc&limit=50
200 {"items":[{"id":1,"status":"pending","title":"Emma","authors":["Jane Austen"],
     "requesterName":"Reader","note":"The Penguin edition if you can.",
     "targetLibraryId":null,"targetLibraryName":null,"failureCode":null,"download":null,…}],"total":4}

POST /admin/book-requests/1/approve {"targetLibraryId":1}
200 {"id":1,"status":"approved","targetLibraryName":"LibA","decidedByName":"Approver",…}
```

- `view=needs_action` is everything waiting for a person: `pending`, `approved` (needs a release), `needs_review`, `failed`. `selfServe=false` leaves out what self-serve users are handling. [live]
- **A library is required.** Order: the one sent, the one on the request, the server's default. None gives `400 BOOK_REQUEST_DESTINATION_REQUIRED`. With a default set, `{}` is enough. [live] The approver can only use libraries they can open (`403 No access to this library`). [live]
- **Trap:** a request approved into a library the requester can't open still becomes `available`, but the book is a 404 for them. BookOrbit doesn't warn. [live] The library is therefore always shown before approving.
- Only the note, library and folder can be set while approving. Title, author and format can't be edited anywhere; language has its own route. [source]
- Only `pending` requests: a second approval gives `400 BOOK_REQUEST_NOT_PENDING` with the current status. [live] Potato reloads and says it was already handled.
- Bulk approval takes ids only, and answers `{updated, failed: [{id, title, reason, errorCode}]}`. [live]
- Declining stores a note that the requester sees. [live] Potato already shows it.
- An approver's own request still starts as `pending`; they can approve it themselves. [live]
- **Auto-approve** is a right on a person, not a rule by title or genre. [source]

After approval, BookOrbit fetches by itself only if automatic picking is on (off by default). With it on, approval led straight to `downloading`. When nothing scored high enough, the request stayed `approved` with `failureCode: BELOW_SCORE_FLOOR`. With it off, it stays `approved` with **no** reason. [live] Potato can't ask which mode is on, because that needs the settings right. It reloads the queue a few seconds after approving and shows what the server says.

---

## 4. Choosing the source

Opening the list is what starts the search; there is no job to start or poll. It works on any request except declined and cancelled ones, even `pending`, but fetching works only from `approved`, `searching` or `failed` and needs a library. [live for pending and downloading, else source]

```
GET /admin/book-requests/1/releases
200 {"releases":[{"indexerId":1,"indexerName":"Stub one","guid":"emma~best",
       "title":"Emma - Jane Austen (epub)","format":"epub","formats":["epub"],"sizeBytes":600000,
       "language":"en","seeders":40,"grabs":210,"fileCount":1,"vipOnly":false,"alreadyGrabbed":false,
       "score":88,"tier":null,"tierName":null,"profileMismatch":null,
       "reasons":[{"code":"authorMatch","points":61},{"code":"knownFormat","points":6,"detail":"epub"},
                  {"code":"expectedSize","points":10},{"code":"seeders","points":11,"detail":"40"}],…}],
     "indexers":[{"indexerId":1,"ok":true,"count":7,"filtered":2,…},
                 {"indexerId":2,"ok":false,"count":0,"failure":"timeout",…}],
     "criteria":{…},"enabledIndexerCount":2,"cached":true,"searchedAt":"…"}

POST /admin/book-requests/1/grab {"indexerId":1,"releaseGuid":"emma~best"}
200 {"id":1,"status":"grabbed","download":{"status":"queued","progressPercent":0,"automated":false,…}}
```

- At most 100 releases, already sorted best first. Results are kept 3 minutes; `refresh=true` searches again. A listed release can be chosen for about an hour. Sources get 20 s each, three at a time, so a search can take a minute. [source]
- **Trap:** after a changed search or language, the plain `GET` keeps returning that changed list for the 3 minutes. Choosing something from the earlier list then fails with `GRAB_RELEASE_REFUSED`. [live] Potato chooses only from the list on screen, and asks with `refresh=true` when opening the page.
- A changed search is scored against the **changed** words, not the request, so a wrong title can score 84. [live]
- Clients send only the two ids. No download address ever reaches Potato.
- One failing source doesn't fail the search; it is named in `indexers`. [live]
- BookOrbit's own automation takes the best release at or above the minimum score, skips ones already tried and retries up to three. A release chosen by a person has no such floor and isn't retried. [source]

**Refusals from `grab`** (`errorCode`):

| Code | Meaning | What Potato would say |
| --- | --- | --- |
| `GRAB_RELEASE_REFUSED` | No usable book file, or no longer listed [live, both] | "This copy can't be used. Choose another." |
| `GRAB_SOURCE_REFUSED`, `GRAB_VIP_REQUIRED` | The source said no [latter live] | "The source didn't give this copy. Choose another." |
| `GRAB_SOURCE_UNAVAILABLE` | The source didn't answer [source] | "The source didn't answer. Try again later, or choose another." |
| `GRAB_CLIENT_REFUSED`, `GRAB_CLIENT_UNAVAILABLE` | The server's downloader is the problem [source] | "BookOrbit couldn't start the download. Check it in BookOrbit." |

A refused attempt leaves the request `approved` with a failed attempt recorded; another can be chosen at once. [live] There is no reject button for a release: you choose another one.

**Self-serve.** `POST /book-requests` with `selfServe: true` answers `approved` at once and BookOrbit does not search by itself; the person must choose. [live] It needs a library (`SUBMIT_DESTINATION_REQUIRED`), the right (`SUBMIT_SELF_FULFIL_FORBIDDEN`), and fewer than ten unfinished ones (`403 SUBMIT_SELF_SERVE_LIMIT`, `limit: 10`). [live] If nothing is chosen for six hours it is cancelled as abandoned. [source]

**Files, magnet links, uploads** are other ways to supply a book by hand, for the same people. Left to the web page.

---

## 5. Scores

`score` is 0 to 100, the sum of `reasons`. [source: `BR/indexers/release-scoring.ts`, checked against live answers]

| Part | Points | Reason codes |
| --- | --- | --- |
| Is it the book? ISBN, or title (70%) and author (30%). Another volume number gives 0 | up to 61 | `isbnMatch`, `titleMatch`, `authorMatch` |
| Format: one the request prefers, another readable one, not stated | 12 / 6 / 2 | `preferredFormat`, `knownFormat`, `unknownFormat` |
| Size plausible (e-book: 20 KB to 400 MB) or not | +10 / −25 | `expectedSize`, `suspiciousSize` |
| How many people share it, levelling off at 60 | up to 12 | `seeders` |
| Free to download at the source | +5 | `freeleech` |
| More than 12 files, perhaps several books | −5 | `likelySeveralBooks` |
| Abridged audiobook | −25 | `abridged` |

Never listed, only counted in `filtered`: a different stated language, nobody sharing it, a format that doesn't fit an e-book. [first two live]

What the test search for "Emma" gave: [live]

| Score | Release | Why |
| --- | --- | --- |
| 88 | EPUB, 40 sharing | full match |
| 88 | EPUB, 8 sharing, needs a paid source account | full match, free download; **failed when chosen** |
| 84 | PDF, 38 MB, 12 sharing | full match |
| 81 | EPUB, 3 sharing | full match, few sharing |
| 41 | *The Watsons*, same author | wrong book |
| 40 | No format stated, 4 KB | right title, impossible size |
| 39 | Collected works, 31 files | not the title; perhaps several books |

So the score doesn't know about paid-account releases, and hardly separates EPUB from PDF. Potato has to show both.

Thresholds: automatic picking needs 80 by default (50 to 100). A separate **arrival check** compares the file itself with the request and needs 70. Administrators can also define quality tiers; tiered releases sort first and automation takes only those. All three are server settings. [source]

**The web page** shows a coloured square with the number, the title, format, size, people sharing, source, labels such as "VIP only" and "Already snatched", why each release scored as it did, the tier it missed, the file list, counts per source, filters, sorting, a search editor and a "Review the download before it is filed" switch. [source]

---

## 6. After choosing

| Status | What a requester can do | What an approver (or self-serve owner) can do |
| --- | --- | --- |
| `pending` | Cancel | Approve, decline, look at releases |
| `approved`, `searching` | Cancel | Choose a release |
| `grabbed`, `downloading` | Cancel, or stop only this download | The same |
| `importing` | Cancel | Cancel |
| `needs_review` | Cancel | Keep it, or say it's the wrong book |
| `failed` | Cancel, hide | Choose another release |
| `available`, `rejected`, `cancelled` | Hide | Hide, delete |

- **Percentage.** `download.progressPercent` and bytes are on the request itself, for the requester too: 0, 42, then 100 and `imported` with `matchedBookId`. [live] `GET /book-requests/:id` is enough; no socket needed.
- **Being checked.** A wrong file was caught: [live]

```
GET /admin/book-requests/2/review
200 {"canFile":true,"heldOnRequest":false,"verification":{"score":30,"threshold":70,"passed":false,
     "reason":"below_threshold","rows":[
       {"field":"title","requested":"Persuasion","imported":"Northanger Abbey","verdict":"mismatch"},
       {"field":"authors","requested":"Jane Austen","imported":"Jane Austen","verdict":"match"},…]},…}
```

  `force-file` files it and the request becomes `available`. `discard-import` makes it `failed`, and another release can be chosen from there. [live, both] The requester sees "needs review" but not the comparison (403). [live]
- **Retries.** Only for releases BookOrbit chose itself, three at most. [source]
- **Failure codes** on a request: those in requests-plan.md section 4. `statusReason` and `download.errorMessage` are the server's own words, and are not for a reader.
- **History.** `attempts` lists each try with its release, source and error. The audit log has the rest, for administrators.
- **Messages.** Two notes only: the requester's `note` when asking and the approver's `decisionNote` when deciding. Notifications exist for submitted, approved, declined, available, needs review, needs a release and failed. The approver's list showed them live.
- **Limits.** None on ordinary requests; ten unfinished self-serve ones.

---

## 7. What the reader sees

Rule: a person without a right sees no trace of it, not even a gray button. BookOrbit's word "release" becomes **copy**.

**Without extra rights: as now.** One gain: tapping a request on its way says "42% of it has arrived." No percentage in the list and no ticking.

**With approval rights.** Everything stays in Store, Requests. No new tab, no badge on Home.

```
 Discover | Requests                      Store, Requests
 ( Find a book to request              )
 My requests                    To handle (3)      <- a word at the right end, only when it isn't 0
```

"To handle" swaps the list in place, as "Search authors" does in results; "My requests" then takes its place at the right. This is the tab itself, so no level is used.

```
 To handle                         My requests
 Emma                                  Approve?
 Jane Austen · for Reader
 Middlemarch                      Choose a copy
 George Eliot · for Reader
 Persuasion                       Right book?
 Jane Austen · for Reader
```

- **Approve?** opens a sheet: "Reader asks for Emma by Jane Austen." The note in quotes. The library, as a choice when there are several (the server's default first). Two words: Decline, **Approve**. Decline asks for a reason, which may be empty. Tapping outside closes the sheet, as everywhere.
- **Choose a copy** (approved or failed) opens the copies page.
- **Right book?** opens a sheet: "You were expecting Persuasion by Jane Austen. What arrived is Northanger Abbey by Jane Austen." Wrong book, **Keep it**.

**The copies page**, one level down, best first, paged like every list:

```
 <  Copies of Emma
 Emma - Jane Austen (epub)                    88
 EPUB · 586 KB
 Emma - Jane Austen illustrated (epub)        88
 EPUB · 586 KB · Needs a paid account
 Emma - Jane Austen scanned (pdf)             84
 PDF · 36 MB
 Emma by Jane Austen                          81
 EPUB · 586 KB · Few people share it
 The Watsons - Jane Austen (epub)             41
 EPUB · 586 KB · Probably another book
 1 source didn't answer.             Search again
```

Four facts per row: **score, format, size, and at most one warning**. The first that applies: already tried; needs a paid account; probably another book (title and author earn under 40 of 61); unlikely size; may be several books; language not stated; few people share it (under 5). No source name, colour, icon, bar or filter in the list.

Tapping a row opens a sheet with the reasons in plain words and the source's name as BookOrbit gives it: "Title and author match. EPUB. The size looks right. 40 people share it. From Stub one." One word: **Get this copy**. Then back to the list, where the request is "On its way".

- "Search again" asks for the title to search, filled in with the current one. Same title: a fresh search.
- While searching: the static line "Looking for copies. This can take a minute."
- Nothing found: "BookOrbit found no copy of Emma. Try again later, or search with a shorter title." No sources: "BookOrbit has nowhere to look for books. An administrator can set that up."

**With the self-serve right.** When asking for a book, the sheet offers "Choose a copy" as its main word instead of Request. It sends the request and opens the copies page. Leaving without choosing keeps the request in My requests as "Choose a copy". Depth: results, copies. That is the limit of two.

**Offline.** Approving and choosing are never queued: by the next sync someone else may have decided. Potato says it can't reach the library.

---

## 8. Corrections to the earlier documents

To be made with the step that touches them.

| Where | Says | Correct |
| --- | --- | --- |
| bookorbit-api.md 3.8, header of `bookorbit/requests.lua` | `/admin/book-requests` and `/book-request-fulfilment` are out of scope by policy | They are the reader's own server. Only server configuration (section 2) stays out |
| CLAUDE.md, content policy | "Requests go to BookOrbit; what BookOrbit does with them is configured server-side" | Still true of sources, but should also allow approving and choosing (decision A) |
| requests-plan.md 1 and bookorbit-api.md 3.8 | Their route lists | Left out language, download cancel, restore, bulk routes, `source-status`, `view` and `selfServe` filters |
| requests-plan.md 3 | "No quota" | Right for ordinary requests. Self-serve ones are limited to ten |
| requests-plan.md 4 | "With automatic fetching off, an approved request … sometimes with a reason attached" | A reason only when it was auto-approved, or when automation is on and gave up. Approved by hand: none |
| requests-plan.md, setup notes | Statuses between approved and available never seen live | `grabbed`, `downloading`, `needs_review` and `failed` now seen, and match its table. `searching` and `importing` passed too fast to catch |
| requests-plan.md 7 | Percentages, library choice and reasons listed as not worth it | Worth it in the small form in section 7 |
| `auth.lua`, `validateKey` | Drops `isSuperuser` | An admin key would look as if it had no rights (step 1) |

---

## 9. Steps

Each is one commit with specs, checked in the emulator against the mock. S is under 80 lines of Lua, M under 200.

**1. Know the rights.** `bookorbit/auth.lua`, `app.lua`. `validateKey` also returns `rights = {approve, choose}`; the sync calls it each time and stores the result with the account; signing in as someone else clears it. Size S, risk low: one small call more per sync. *Tests:* each permission, superuser, a right withdrawn. *Mock:* keys for an approver and a self-serve user.

**2. The calls.** `bookorbit/requests.lua`: `queue`, `approve`, `decline`, `copies`, `get`, `review`, `keep`, `discard`, plus `copyFacts(release, attempts)` for the four facts and the sentence. One helper picks the base path. A release search needs a 90 s timeout. Size M, risk low, nothing visible. *Tests:* paths per right, every error code in section 4, every warning and their order. *Mock:* these routes with BookOrbit's rules (statuses, library required, 403 per right, changed search kept 3 minutes), and made-up releases like those in section 5, from "Source one" and a silent "Source two". This is the largest piece of mock work.

**3. To handle, with Approve and Decline.** `screens/store.lua`. The swap, the rows, the approve sheet with its library choice, the decline prompt, a reload 3 s after approving. Size M, risk medium: it acts on other people's requests, so a stale row must reload rather than fail. *Tests:* hidden without the right; library choice absent with one library; already handled by someone else; 403 hides the list.

**4. The copies page.** New `screens/copies.lua`, opened from "Choose a copy". Size M, risk medium: long searches on slow Wi-Fi. *Tests:* order kept, warnings, paging, nothing found, no sources, a refused copy returns to the list and is marked as tried.

**5. Right book?** `screens/store.lua`. The sheet with Wrong book and Keep it. If the file is gone, or the server can't file it (`canFile` false), or it holds several books: "Finish this one in BookOrbit on the web." Size S, risk low. *Tests:* those three, keep, discard then choose again.

**6. Choose while asking.** `screens/store.lua`, `requests:submit`. Only with the self-serve right. Includes the library choice when the server has no default, and the limit of ten in plain words. Never queued offline. Size S, risk medium: a request left alone is cancelled after six hours. *Tests:* `selfServe` never sent without the right; joining someone else's request; the limit.

**7. How far along.** `requests:describe`. "42% of it has arrived" in the sheet for a request being downloaded, from one `GET` when tapped. Size S, risk low.

Steps 1 to 4 are the useful whole; 5 completes them. 6 and 7 can wait. Each step updates design.md and bookorbit-api.md, and the key hint at sign-in mentions the optional rights after step 3.

**Skipped, and why**

| Skipped | Reason |
| --- | --- |
| Sources, download clients, automatic rules, tiers | Server configuration |
| Uploads, magnet links, torrent files | Nothing to paste or upload from on an e-reader |
| Bulk actions, filters, tabs, sort orders, people filter | A home library's queue is short |
| File list, release covers, tier details, sharing ratio | The refusal and the one warning cover what matters |
| Choosing the download client, "review before filing", folder | BookOrbit decides well by itself |
| Closing with an existing book, choosing one out of a pack, deleting for everyone | Rare; the web page does it |
| Changing the language | Ask again in the other language |
| Notifications, live socket | The list says the same without keeping Wi-Fi on |
| Approving offline | Someone else may have decided meanwhile |

---

## 10. Decisions

| | Question | Suggestion |
| --- | --- | --- |
| A | May Potato approve requests and choose copies, and may the policy line in CLAUDE.md say so? | Yes: "Approving and choosing among what BookOrbit found is fine; configuring sources is not" |
| B | Should this device's key have "Manage book requests"? Anyone holding the device can then approve | Yes for the owner's own device, no for anyone else's. No PIN |
| C | Should the owner's own requests skip approval and go straight to choosing? | Yes: also tick "Download books directly" (step 6) |
| D | Show the score as a number or in words? | The number, with the reasons in words behind a tap |

For any of this, a new API key is needed in BookOrbit with those boxes ticked, and a default library set in its request settings saves a question on every approval.

---

## 11. As built

Decisions: A yes, B yes without a PIN, C yes and only for those with the right, D numbers. Changes to the plan above:

- **Copy rows show the source.** Score at the right; under the title: source, format, size, then at most one warning. A long source name is shortened, the rest never. No stated format reads "Format not stated"; a missing size is left out.
- Several formats are all shown, up to three, then "+2".
- "Few people share it" goes before "Language not stated": many sources never state a language.
- An approved or failed request opens its sheet first, with Choose a copy as the main word, so one's own request can still be cancelled there.
- A result someone else has already asked for offers Request, not Choose a copy: only the first person to ask may choose.
- Without a library of BookOrbit's own choice for new books, Potato asks which one before filing a request to choose for.
- A file can be held although it is the right book, because its name is taken in the library. Keep it then fails, and Potato sends the reader to BookOrbit on the web.
- The sign-in page doesn't mention the extra rights, so nobody without them hears of them.
