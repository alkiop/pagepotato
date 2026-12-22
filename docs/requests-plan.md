# Requests: how BookOrbit works, and what Potato should change

> Approving, choosing a copy, scores and percentages came later: see docs/requests-plan-2.md, whose section 8 corrects this document.

Status: **steps 1 to 7 are built** (2026-12-22); step 8 was left out. Written against BookOrbit 3.13.0. Section 7 describes Potato before the change. Potato's own code then ran submit, join, leave, cancel, a read-only key and a hidden fulfilled book against the same throwaway server; all answered as described here.

Each fact is marked **[live]** (seen on a throwaway BookOrbit 3.13.0 built from the `v3.13.0` tag, driven over HTTP) or **[source]** (read from the code at that tag).

How the live run was set up, and its limits:

- Three ordinary users, one admin, two small libraries, no indexer, no download client. Decisions were made by hand with the admin account.
- The test server had no internet, so real metadata sites could not answer. Live search results came from a made-up local provider that BookOrbit called over its external-provider interface: the stream format is real, the books are not. How the real sites behave is [source].
- Statuses between `approved` and `available` (`searching`, `grabbed`, `downloading`, `importing`, `needs_review`) and `failed` were never seen live.
- The BookOrbit iOS and Android apps are closed source. Nothing here describes what they send.

Source paths are in `bookorbit/bookorbit`. `BR` = `server/src/modules/book-request`, `MF` = `server/src/modules/metadata-fetch`, `WEB` = `client/src/features/book-requests`.

---

## 1. The flow, step by step

| Step | Call | Notes |
| --- | --- | --- |
| Providers | `GET /metadata-fetch/providers` | `[{key, label, identifiable, source, coverPriority?…}]` [live] |
| Search | `GET /metadata-fetch/stream` | Server-sent events, one per result [live] |
| Availability | `POST /book-requests/availability` | Up to 50 items; needs a **write** key [live] |
| Submit | `POST /book-requests` | `201 {request, subscribed}` [live] |
| List / one | `GET /book-requests`, `GET /book-requests/:id` | Includes requests you joined [live] |
| Counts | `GET /book-requests/summary` | `{pending, active, mine, mineTotal, allTotal}` [live] |
| Cancel | `POST /book-requests/:id/cancel` | Requester only; not for people who joined [live] |
| Leave | `DELETE /book-requests/:id/subscription` | `204`; for people who joined [live] |
| Hide | `POST /book-requests/:id/dismiss` | Finished requests only; hides it for you alone [live] |
| Notifications | `GET /notifications` | Needs `notification_access`, which Potato's key isn't asked to have [live] |

### Search

`GET /metadata-fetch/stream?title=war+of+the+worlds&mediaKind=ebook&resultsPerProvider=20` [live], shortened:

```
event: provider-status
data: {"provider":"openLibrary","outcome":"failed"}

data: {"provider":"testlib","providerId":"war-en","title":"The War of the Worlds","authors":["H. G. Wells"],
       "publishedYear":1898,"language":"en","isbn13":"9780141441030","coverUrl":"https://covers.example.org/war.jpg",
       "seriesName":"Wells Classics","seriesIndex":"2",…}

event: provider-status                      (20 s later)
data: {"provider":"slowlib","outcome":"timeout"}
```

- **At least one of `title`, `author`, `isbn`** (or `bookId`) is needed; otherwise `400`. `resultsPerProvider` is 1 to 20. [live]
- **Author works as its own field**, but not every source supports it. Google, Goodreads, Amazon, iTunes, Kobo, Open Library and Hardcover accept author alone [source, `MF/providers/*`]. ComicVine doesn't [source], and external providers are skipped without any status event [live].
- **A title search does not match author names.** With the book in the provider, `title=wells` and `title=dracula stoker` both returned nothing; `title=time&author=wells` returned it. [live] The server drops results whose title doesn't resemble the `title` text (`MF/candidate-relevance.ts`).
- **`seriesIndex` is text** (`"2"`, `"1.5"`), not a number. [live]
- The stream ends when the last source finishes, so one slow source holds up the end even though results arrived at 0.1 s. [live] Built-in sources get 15 s each, Kobo 30 s; external ones up to 30 s. [source]
- `provider-status` is sent only for sources that didn't finish: `timeout`, `throttled` or `failed`. It is not complete: with no internet, Open Library reported `failed`, but Goodreads, Amazon and iTunes reported nothing. [live]
- Errors come as a normal `400` before the stream opens. An unknown provider name gives an empty stream. [live]

### Availability

```
POST /book-requests/availability
{"items":[{"title":"The Time Machine","author":"H. G. Wells","isbn13":"9780141439976","mediaKind":"ebook"}]}
→ 200 [{"ownedBookId":1,"existingRequestId":null,"existingRequestStatus":null,"alreadySubscribed":false}]
```

- Someone else has asked for it: `existingRequestId` set and `alreadySubscribed: false`. You have: `true`. [live]
- Only running requests count. A rejected or finished one isn't reported. [live]
- A book in a library you can't see is reported as not owned. [live]
- One bad item (a title over 500 characters) fails the whole batch with `400`. [live]
- An empty list is a harmless way to test a key: `200 []` with a good one, `403 API_KEY_READ_ONLY` with a read-only one. [live]

### Submit, list, cancel, leave, hide

- `mine` in the summary counts requests still running; `mineTotal` counts all that aren't hidden. Cancelling one moved `mine` from 4 to 3 and left `mineTotal` at 4. [live] `docs/bookorbit-api.md` says otherwise and needs correcting.
- The list has no "changed since" filter. [source, `BR/dto/list-book-requests.dto.ts`]
- **Cancelling cancels for everyone.** People who joined see `cancelled`. [live]
- Someone who joined and calls `cancel` gets `403 BOOK_REQUEST_ACTION_FORBIDDEN`, "You cannot cancel this book request". The requester calling `subscription` gets `400`. [live]
- Hiding a request that's still running gives `400`. [live]
- Cancelling works from every status except `rejected`, `cancelled` and `available`. [live for pending, approved, rejected and cancelled; rest source]

### From fulfilled request to library book

The request becomes `available` and `matchedBookId` is the library book. `GET /koreader/plugin/catalog/books/:id` with the reader's sync login then gives its files. [live] Two dead ends:

- The book is in a library this reader can't see: the request still says `available` with a `matchedBookId`, but the catalogue answers `404 Book 2 not found`. [live]
- `matchedBookId` can be empty, when an admin closes the request with a Library Dock file, or the import reports no book. [source, `BR/fulfillment/request-verification.service.ts`]

---

## 2. What to send

`POST /book-requests`. Unknown fields are refused (`400 property foo should not exist`). [live] Limits: `BR/dto/create-book-request.dto.ts` [source].

| Field | Needed? | Limits | Does it change which book arrives? |
| --- | --- | --- | --- |
| `mediaKind` | **Yes** | `ebook` or `audiobook` (comics are `ebook`) | Yes: decides which file types count |
| `title` | **Yes** | 1 to 500 characters | **Yes**, main search text |
| `authors` | No | 50 names of 255 | **Yes**; only the first is searched |
| `isbn13`, `isbn10` | No | 20 | **Yes, the strongest signal** |
| `metadataSources` | No | 20; each needs `providerKey`, `providerId`, `providerLabel` (100) | **Yes**: their ISBNs are tried too, up to 8 in all |
| `language` | No | 20; stored as a short code (`English` → `en`) | **Yes, a strict filter**: files marked as another language are refused |
| `seriesName` | No | 500 | Helps read volume numbers |
| `seriesIndex` | No | Whole number, 0 or more; `1.5` is refused | **Yes**: a file with a different volume number gets no points for matching |
| `preferredFormats` | No | 20 | Slightly: ranks, never excludes |
| `publishedYear`, `subtitle` | No | 0 to 9999; 500 | Only in the check after download |
| `coverUrl` | No | 2048, `http(s)` | No, display only |
| `providerKey`, `providerId` | No | 50; 255 | No, used to spot duplicates |
| `note` | No | 2000 | No, read by the approver |
| `targetLibraryId`, `targetFolderId` | No | A library you can see | Where it's filed |
| `targetBookId`, `userId`, `selfServe` | No | – | Not for Potato; the last two need extra permissions |

Matching rules are [source]: `BR/indexers/release-scoring.ts`, `BR/indexers/indexer-search.service.ts`, `BR/fulfillment/request-automation.service.ts`. The limits marked by example (title, whole number, cover address, language length, unknown field, missing label) were also refused [live].

A good Potato request:

```json
{ "mediaKind": "ebook", "title": "The War of the Worlds", "authors": ["H. G. Wells"],
  "isbn13": "9780141441030", "publishedYear": 1898, "language": "en",
  "seriesName": "Wells Classics", "seriesIndex": 2, "coverUrl": "https://covers.example.org/war.jpg",
  "providerKey": "testlib", "providerId": "war-en",
  "metadataSources": [{ "providerKey": "testlib", "providerId": "war-en", "providerLabel": "Testlib", "isbn13": "9780141441030" }],
  "preferredFormats": ["epub"] }
```

The answer is the full request, shortened here [live]:

```json
{ "request": { "id": 2, "userId": 2, "status": "pending", "title": "The War of the Worlds", "decisionNote": null,
    "matchedBookId": null, "statusReason": null, "failureCode": null, "subscribers": [], "download": null,
    "dismissed": false, "createdAt": "…", "updatedAt": "…" },
  "subscribed": false }
```

### What BookOrbit's own web page sends [source, `WEB`]

- **Language is the reader's choice, never the edition's.** Its code comment says copying the edition's language "is how a request for a book became a request for a translation". The choice comes from `GET /user-preferences/book-requests`, which Potato's key can read: `{"settings":{"defaultLanguage":null}}` until someone sets it [live]. If unset, it uses the page's own language.
- It leads with the most complete record of a book (cover, then ISBN, then year), not the first to arrive.
- It asks availability for every record of a book and combines the answers.
- It has separate Title and Author boxes, and "Request anyway" when a search finds nothing.
- It says when some sources didn't respond.

### Refusals

Rule violations are `400` with a list of messages and no code. The rest carry an `errorCode` [live unless marked]:

| Code | Meaning |
| --- | --- |
| `SUBMIT_TITLE_REQUIRED` (400) | Blank title |
| `SUBMIT_LIBRARY_FORBIDDEN` (403) | That library isn't yours to use |
| `SUBMIT_DESTINATION_REQUIRED` (400) | Your requests approve themselves, but no destination library is set |
| `SUBMIT_ON_BEHALF_FORBIDDEN`, `SUBMIT_SELF_FULFIL_FORBIDDEN` (403) | Potato never triggers these |
| `SUBMIT_SELF_SERVE_LIMIT` [source] | 10 self-fulfilled requests at once; doesn't apply to Potato |

---

## 3. Keys, permissions and limits

| Key | Read list | Availability, submit |
| --- | --- | --- |
| BookOrbit's default new key (read, no permissions) | `403 Missing permission: book_request_access` | `403 API_KEY_READ_ONLY` |
| Read key with the permission | works | `403 API_KEY_READ_ONLY` |
| Write key without the permission | `403 Missing permission…` | the same |
| **Write key with `book_request_access`** | works | works |
| Unknown key | `401 Invalid API key` | `401` |

All [live]. So Potato needs a key set to **Read and write** with the **book requests** permission.

- **New keys expire after 90 days** unless "never" is chosen. [live]
- `GET /auth/me` lists a key's permissions but not whether it can write. [live] Setup therefore accepts a read-only key that fails on the first request.
- Search and the provider list need no permission. [live]
- **Approval.** A request waits as `pending` unless both the account and the key hold `book_request_auto_approve`. The same account asking with a key that lacks it got `pending`. [live] Self-approved requests need a default ebook library on the server; without one the request is refused with `SUBMIT_DESTINATION_REQUIRED`, and with one it's `approved` at once. [live]
- An admin can't approve without a destination library either (`BOOK_REQUEST_DESTINATION_REQUIRED`). [live]
- **No quota or rate limit** on ordinary requests: 200 calls in under a second all passed. [live] Repeated bad keys from one address are throttled (`429`). [source]

---

## 4. Statuses

```
pending ─► approved ─► searching ─► grabbed ─► downloading ─► importing ─► available
   │           ▲            │                                     │  └──► needs_review ─► available
   ├► rejected └────────────┘ (nothing found, reason attached)    └─────► failed ─► (retry)
   └► cancelled   (possible from any step before available)
```

[source; pending → approved / rejected / cancelled / available, and approved → cancelled, also live]

| BookOrbit | What it means to a reader | Potato today | Suggested word | Suggested sentence |
| --- | --- | --- | --- | --- |
| `pending` | Someone must say yes | Pending | **Waiting** | "is waiting for approval." |
| `approved` | Yes, but nothing has been found yet, or someone must pick a file | Approved | **Approved** | "is approved. BookOrbit doesn't have a copy yet." |
| `searching`, `grabbed`, `downloading`, `importing` | On its way | Approved | **On its way** | "is on its way. It downloads here when it's ready." |
| `needs_review` | Arrived, but BookOrbit isn't sure it's the right book | Approved | **Being checked** | "arrived, and someone needs to check it's the right book." |
| `available` | In the library | Fulfilled | **Ready** | (opens the book) |
| `rejected` | Someone said no | Declined | **Declined** | "was declined." plus the note |
| `failed` | It tried and couldn't | Failed | **Couldn't get it** | "BookOrbit couldn't get …" plus a plain reason |
| `cancelled` | Withdrawn | hidden | hidden | – |

**`approved` can last forever.** With automatic fetching off, an approved request just sits there, sometimes with a reason attached. [live]

```json
{ "status": "approved", "failureCode": "AUTOMATION_DISABLED",
  "statusReason": "Automatic grabbing is off, so this one needs a release picked by hand" }
```

`failureCode` is one of [source]: `AUTOMATION_DISABLED`, `NO_DESTINATION`, `ATTEMPT_LIMIT`, `SEARCH_FAILED`, `NO_SOURCES_CONFIGURED`, `NO_SOURCES_ENABLED`, `MEDIUM_UNCOVERED`, `PROFILE_EXCLUDED_ALL`, `ALL_TRIED`, `BELOW_SCORE_FLOOR`, `ALL_BLOCKED`, `ABANDONED`, `DOWNLOAD_UNREADABLE`. A reader needs only three sentences for these:

- "Nothing suitable was found yet." (`ALL_TRIED`, `BELOW_SCORE_FLOOR`, `PROFILE_EXCLUDED_ALL`, `ALL_BLOCKED`, `ATTEMPT_LIMIT`)
- "Someone needs to find this one by hand." (`AUTOMATION_DISABLED`, and any code Potato doesn't know)
- "BookOrbit isn't set up to get this book." (`NO_*`, `MEDIUM_UNCOVERED`)

`statusReason` is technical English that can include server paths, so it shouldn't be shown. `decisionNote` is written by a person and should be; people who joined can read it too. [live]

---

## 5. Duplicates, owned books, authors, formats

- **Same book, already being fetched:** the server joins you to the existing request and answers `subscribed: true`. It matches on ISBN, provider id, or title plus first author. [live by repeat submit; matching rules source, `BR/book-request-dedupe.service.ts`]
- **Your own repeat** also answers `subscribed: true`, with no second request. Six identical submits at once made one request. [live]
- **A book you already own is not stopped.** Submitting one made an ordinary new request. [live] The exception is accounts with content filters that exempt their own requests. [source] The comment in `store.lua`, "the server settles duplicates itself", is wrong for owned books.
- **After a request finishes, is cancelled or declined,** asking again makes a new one. [live for available and cancelled]
- **Another-language title** counts as a different book. [live]
- **Formats and audiobooks:** one request is one medium. A combined ebook and audiobook request exists [source]; Potato can't play audio.

## 6. Offline

There's no idempotency key, but the joining rule does the same job while a request is running: sending again after a lost answer is safe. [live] The gap is a request that finished or was declined in between, which would be filed again. Potato's replay checks availability first, which covers books now in the library. That is enough; no change needed.

---

## 7. Gap analysis

### Wrong today

| # | Problem | Why it matters |
| --- | --- | --- |
| W1 | Potato sends the **edition's language**. | If a French record arrives first, the request is for the French book and English copies are refused. Confirmed by running Potato's own code on such a record. |
| W2 | Potato **never sends the series number**: it expects a number, BookOrbit sends text. | Loses the check that stops volume 3 arriving for volume 2. Confirmed the same way. |
| W3 | Someone who **joined** a request is offered "Cancel request", which fails with "Your BookOrbit account isn't allowed to request books". | Untrue, and they can't get out. |
| W4 | A **read-only key** is reported as a sign-in problem, and setup accepts one. | The reader can't tell what to fix. |
| W5 | If sources fail or time out, Potato says "BookOrbit found nothing". | Untrue; the reader gives up. |
| W6 | An **owned book can be requested again**: only one record per book is checked, and if the check fails every row says Request. | The server doesn't stop it. |
| W7 | A fulfilled request without a book id says it's "approved" and will download. | It never will. |
| W8 | A fulfilled book the reader can't see is marked New and its download retried at every sync, forever. | A book that never opens, and wasted Wi-Fi. |

### Missing

| # | Gap |
| --- | --- |
| M1 | **Author search.** Typing an author, or a title and author together, finds nothing. The API supports author. |
| M2 | Nothing says someone else already asked, or that you joined their request. |
| M3 | Requests can only be cancelled while pending; the server allows it until the book arrives. |
| M4 | "Approved" covers everything from "nobody is looking" to "nearly here". Failure reasons are raw server text. |
| M5 | The first record to arrive leads, even without a cover or ISBN. |
| M6 | A search can hold the screen for 45 s when results came in the first second. |
| M7 | A request that can't be sent says "Not sent yet" forever, without saying why. |
| M8 | No way to ask for a book the search doesn't find. |

### Nice to have, suggest skipping

Audiobooks and combined requests; picking a library, folder or format; a note to the approver; live download percentages; the notifications list (checking the list at each sync is enough); un-hiding requests; bulk actions; filter tabs; covers in search results. Each adds a control or a network call for little gain on an e-reader. Fetching files yourself (`selfServe`, releases) is out of scope by policy.

---

## 8. The plan

In order. Each step is its own commit and works alone. S is under about 40 lines, M under about 120, tests not counted. Unit tests go in `tools/margin/spec/unit/requests_spec.lua`, end-to-end ones in `tools/margin/spec/integration/mock_server_spec.lua`.

### Step 1. Ask for the right book (W1, W2, M5) — S, low risk, needs decision A — built

**As built, language differs from the plan below.** Settings has "Request books in", a checklist of the languages the reader reads. Until they choose, it is BookOrbit's `defaultLanguage`, or English. One language chosen: always sent. Several: the one the search records are in, if there is exactly one; otherwise the confirm sheet offers up to three, likeliest first. A language outside the list is never sent.

- **Files:** `bookorbit/requests.lua` (`group`, `buildSubmission`, `submit`).
- **Change:** `language` becomes the account's `defaultLanguage`, or English if unset. Read the series number from text; leave out part numbers like 1.5, which the server refuses. Lead each book with its most complete record: ISBN, cover, year. Prefer `displayTitle`. Trim over-long text to the limits, and leave out an over-long subtitle or cover address.
- **Reader sees:** nothing new, except that the right book arrives.
- **Tests:** a French record first still sends `en`; `"2"` sends 2, `"1.5"` sends nothing; the record with an ISBN leads.
- **Mock:** send `seriesIndex` as text, use the real key `openLibrary`, add `/user-preferences/book-requests`, refuse unknown fields and non-whole series numbers.

### Step 2. Tell the truth when something is refused (W4, M7) — S, low risk — built

- **Files:** `bookorbit/auth.lua`, `app.lua` (`explain`), `screens/store.lua` (`explain`, `tapped`), `screens/signin.lua`.
- **Change:** choose the sentence by error code. Setup also posts an empty availability list, which catches a read-only key.
- **Reader sees:** on the sign-in screen, "This key can only read. In BookOrbit, make a key with Read and write access and the book requests permission." The hint under the key field says the same, and to choose no expiry. A request that can't be sent shows its reason when tapped.
- **Tests:** each kind of key gets its own sentence. **Mock:** a read-only key and a key without the permission.

### Step 3. Let people leave a request, and cancel later (W3, M3) — S, low risk — built

- **Files:** `bookorbit/requests.lua` (`cancel`), `screens/store.lua` (`tapped`).
- **Change:** if `cancel` answers `BOOK_REQUEST_ACTION_FORBIDDEN`, call `DELETE …/subscription`. No need to store who the user is. Offer "Cancel request" on every running status.
- **Reader sees:** the existing sheet of one sentence and two words, now working for joined requests and after approval.
- **Tests:** the requester cancels; a joined reader leaves and the other person's request survives. **Mock:** a second user, the leave route, and the real rules for cancel and hide.

### Step 4. Honest search results (W5, W6, M2, M6) — M, low risk — built

- **Files:** `bookorbit/requests.lua` (`SEARCH_TIMEOUT`, availability across a group), `screens/store.lua` (`search`, `Results`).
- **Change:** stop at 20 s and show what arrived. Check up to 50 records, leads first, and combine per book: owned or requested by any record wins.
- **Reader sees:** one quiet grey line under the results when it applies, "Some sources didn't answer, so this may not be everything." With no results and a failed source: "Some book sources didn't answer. Try again in a few minutes." A book someone else asked for keeps the Request pill, with "Someone has already asked for this" as its small second line. After joining: "Added you to the request that was already there." If the library check failed, the confirm sheet adds "Potato couldn't check whether your library already has it."
- **Tests:** failed source; slow source with partial results; only the second record is owned; join. **Mock:** provider-status events and a slow source.

### Step 5. Search by author (M1) — S, low risk, needs decision B — built

- **Files:** `screens/store.lua` (`search`, `Results`, the hint). `requests.lua` already accepts `author`.
- **Reader sees:** the results screen gets one word at the top right, "Search authors", which runs the same text as an author search; on author results it reads "Search titles". When a title search finds nothing, the sentence offers it: "Nothing with that title. If it's an author's name, search authors." The keyboard sheet doesn't change.
- **Limit:** "dracula stoker" in one box still finds nothing. The empty message should say to type just the title or just the author.
- **Tests:** the word sends `author=` and not `title=`. **Mock:** stop matching author names in a title search, as the real server does.

### Step 6. Words that mean something (M4) — S, low risk, needs decision C — built

- **Files:** `bookorbit/requests.lua` (`STATUS_MAP`), `screens/store.lua` (`STATUS`, `tapped`), `docs/design.md`.
- **Reader sees:** the words and sentences in section 4. Same rows, plain text at the right edge, no colour, icon or percentage.
- **Tests:** one case per status; no `statusReason` text reaches the screen. **Mock:** set a `failureCode` from the test controls.

### Step 7. Fulfilled dead ends (W7, W8) — S, low risk — built

- **Files:** `bookorbit/requests.lua` (`pollAndDeliver`), `app.lua` (New badge), `screens/store.lua` (`tapped`).
- **Change:** stop retrying when the catalogue says the book doesn't exist for this reader, and keep retrying for network trouble. Mark New only books the reader's library contains.
- **Reader sees:** "BookOrbit has this book, but your account can't open it. Ask whoever runs your library.", with "Remove from list". The same sheet covers a missing book id.
- **Tests:** a 404 is tried once; a timeout is retried; neither shows a phantom New. **Mock:** a fulfilled request pointing at a hidden book, and one with no book id.

### Step 8. Ask for a book the search can't find (M8) — S, medium risk, needs decision D — not built

- **Files:** `screens/store.lua`, `bookorbit/requests.lua` (a submission without a provider; the outbox key falls back to the title).
- **Reader sees:** on an empty result only, a "Request anyway" pill, then a sheet: "Ask for “…” as you typed it?"
- **Risk:** no ISBN or cover, so the wrong book is likelier and typos become requests. Suggest leaving it out until someone misses it.

Afterwards, correct `docs/bookorbit-api.md` §3.8: the meaning of `mine`, `seriesIndex` as text, the language rule, leaving a request, and write access for availability.

Steps 1 to 3 are the smallest set that makes requests trustworthy. Steps 4 to 7 make them pleasant.

---

## 9. Decisions for the owner

- **A. Language.** Decided: the reader's own list, "Request books in" (step 1). Was suggested: the language set in BookOrbit's request settings, or English if none is set. The alternative is any language, which can bring a translation.
- **B. Author search.** Decided as suggested: one word on the results screen. The alternative is a second box on the keyboard sheet, which handles title plus author together but adds a field to every search.
- **C. Status words.** Decided as suggested: Waiting, Approved, On its way, Being checked, Ready, Declined, Couldn't get it. This replaces the four words in the brief.
- **D. "Request anyway".** Decided as suggested: leave out for now.
- **E. Approval.** Should requests from the reader wait for a yes, or approve themselves? This is a BookOrbit setting, not a Potato change: the account and the key both need auto-approve, and the server needs a default ebook library. Without that library every request is refused.
- **F. The key.** Check that the one in use is Read and write, has the book requests permission, and doesn't expire. New keys last 90 days by default.
- **G. iPhone check.** The iOS app can't be read, so matching it needs a look on a phone: its status words, whether it offers author search, and what it does with a book already in the library.
