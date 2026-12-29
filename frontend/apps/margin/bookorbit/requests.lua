--[[--
Book requests: find a book, check availability, file a request, follow it;
and, for those allowed to, approve requests and choose among the copies
BookOrbit found.

Uses the API key (docs/bookorbit-api.md, section 3.8). Content policy
(CLAUDE.md section 2): everything here is a call to the reader's own BookOrbit.
Which sources and download clients it uses is configured there, never here.

Search runs over BookOrbit's metadata search, which is an SSE stream
(GET /metadata-fetch/stream). Fulfilled requests (status `available` with
`matchedBookId`) are reported by poll() so the shell can download them.
]]

local Errors = require("apps/margin/bookorbit/errors")
local Sse = require("apps/margin/bookorbit/sse")

local Requests = {}
Requests.__index = Requests

local ON_ITS_WAY = { "On its way", "%s is on its way. It downloads here when it's ready." }

--- BookOrbit status -> the word in the list, and the sentence behind it (docs/design.md).
Requests.STATUS = {
    pending = { "Waiting", "%s is waiting for approval." },
    approved = { "Approved", "%s is approved. BookOrbit doesn't have a copy yet." },
    searching = ON_ITS_WAY,
    grabbed = ON_ITS_WAY,
    downloading = ON_ITS_WAY,
    importing = ON_ITS_WAY,
    needs_review = { "Being checked", "%s has arrived, and someone needs to check it's the right book." },
    available = { "Ready", "BookOrbit has %s, but your account can't open it. Ask whoever runs your library." },
    rejected = { "Declined", "%s was declined." },
    cancelled = { "Cancelled", "%s was cancelled." },
    failed = { "Couldn't get it", "BookOrbit couldn't get %s." },
}

local NOT_FOUND, NOT_SET_UP = "Nothing suitable was found yet.", "BookOrbit isn't set up to get this book."
local FAILURES = {
    ALL_TRIED = NOT_FOUND, BELOW_SCORE_FLOOR = NOT_FOUND, PROFILE_EXCLUDED_ALL = NOT_FOUND, ALL_BLOCKED = NOT_FOUND, ATTEMPT_LIMIT = NOT_FOUND,
    NO_DESTINATION = NOT_SET_UP, NO_SOURCES_CONFIGURED = NOT_SET_UP, NO_SOURCES_ENABLED = NOT_SET_UP, MEDIUM_UNCOVERED = NOT_SET_UP,
}

Requests.SEARCH_TIMEOUT = 20 -- BookOrbit gives most sources 15 s; the stream stays open for the slowest one
Requests.SEARCH_IDLE_TIMEOUT = 20
Requests.RESULTS_PER_PROVIDER = 20
Requests.MAX_METADATA_SOURCES = 20
Requests.POLL_LIMIT = 50
Requests.COPIES_TIMEOUT = 90 -- three sources at a time, 20 s each

--- What "Request books in" offers: code, name, and the other codes sources use.
Requests.LANGUAGES = {
    { "en", "English", "eng" }, { "fr", "French", "fre", "fra" }, { "de", "German", "ger", "deu" },
    { "es", "Spanish", "spa" }, { "it", "Italian", "ita" }, { "pt", "Portuguese", "por" }, { "nl", "Dutch", "dut", "nld" },
    { "sv", "Swedish", "swe" }, { "da", "Danish", "dan" }, { "no", "Norwegian", "nor", "nb", "nn" }, { "fi", "Finnish", "fin" },
    { "pl", "Polish", "pol" }, { "cs", "Czech", "cze", "ces" }, { "ro", "Romanian", "rum", "ron" }, { "ru", "Russian", "rus" },
    { "uk", "Ukrainian", "ukr" }, { "el", "Greek", "gre", "ell" }, { "tr", "Turkish", "tur" }, { "ar", "Arabic", "ara" },
    { "he", "Hebrew", "heb" }, { "hi", "Hindi", "hin" }, { "zh", "Chinese", "chi", "zho" }, { "ja", "Japanese", "jpn" },
    { "ko", "Korean", "kor" },
}

function Requests.new(ctx)
    return setmetatable({ ctx = ctx }, Requests)
end

--- The word for a request, and what to tell the reader about `book` ("Emma by Jane Austen").
-- BookOrbit's own statusReason is for its administrator; the approver's note is for the reader.
function Requests.describe(item, book)
    local status = Requests.STATUS[item.status] or Requests.STATUS.approved
    local sentence = status[2]:format(book or item.title)
    if item.status == "rejected" and item.decisionNote then
        sentence = sentence .. "\n\n" .. item.decisionNote
    elseif item.failureCode and (item.status == "approved" or item.status == "failed") then
        sentence = sentence .. " " .. (FAILURES[item.failureCode] or "Someone needs to find this one by hand.")
    elseif status == ON_ITS_WAY and item.download and (tonumber(item.download.progressPercent) or 0) >= 1 then
        sentence = sentence .. (" %d%% of it has arrived."):format(item.download.progressPercent)
    end
    return status[1], sentence
end

function Requests.onItsWay(item) return Requests.STATUS[item.status] == ON_ITS_WAY end

--- The book a fulfilled request delivered. All fulfilment paths in BookOrbit
-- 3.13 set matchedBookId; targetBookId is only the book a new medium joins.
function Requests.fulfilledBookId(item)
    if type(item) ~= "table" or item.status ~= "available" then return nil end
    return tonumber(item.matchedBookId) or tonumber(item.targetBookId)
end

--- Adds the book a request delivered to the server item.
function Requests.decorate(item)
    if type(item) ~= "table" then return item end
    item.fulfilled_book_id = Requests.fulfilledBookId(item)
    return item
end

---------------------------------------------------------------------------
-- Languages
---------------------------------------------------------------------------

local language_codes = {}
for _, language in ipairs(Requests.LANGUAGES) do
    for _, name in ipairs(language) do language_codes[name:lower()] = language[1] end
end

--- "English", "eng" and "en-GB" -> "en". Nil when a record states no language.
function Requests.languageCode(text)
    local word = type(text) == "string" and text:lower():match("^%s*([^%s_%-,;(]+)")
    return word and (language_codes[word] or word) or nil
end

function Requests.languageName(code)
    for _, language in ipairs(Requests.LANGUAGES) do
        if language[1] == code then return language[2] end
    end
    return code:upper()
end

--- The languages the reader wants books in. Until they choose: BookOrbit's own setting, or English.
function Requests:languages()
    return self.ctx.store:ns("settings").request_languages
        or { self.ctx.store:ns("requests").default_language or "en" }
end

function Requests:setLanguages(codes)
    self.ctx.store:ns("settings").request_languages = codes
    self.ctx.store:markDirty()
    self.ctx.store:save()
end

--- The languages worth asking for a book in, likeliest first. A request carries one, and
-- BookOrbit refuses files in any other: more than one here means the reader has to say.
function Requests:languageChoices(records)
    local wanted, count = self:languages(), {}
    for _, record in ipairs(records) do
        local code = Requests.languageCode(record.language)
        if code then count[code] = (count[code] or 0) + 1 end
    end
    local choices = {}
    for _, code in ipairs(wanted) do
        if count[code] then
            local at = #choices + 1
            while at > 1 and count[choices[at - 1]] < count[code] do at = at - 1 end
            table.insert(choices, at, code)
        end
    end
    if #choices == 0 then choices = wanted end
    return { unpack(choices, 1, 3) }
end

---------------------------------------------------------------------------
-- Search
---------------------------------------------------------------------------

--- Metadata providers enabled on the server, as { key = label }.
function Requests:providers()
    if self.provider_labels then return self.provider_labels end
    local body, err = self.ctx.http:call("GET", "/metadata-fetch/providers", { auth = "key" })
    if not body then return nil, err end
    local labels = {}
    for _, provider in ipairs(body) do
        if type(provider) == "table" and provider.key then labels[provider.key] = provider.label or provider.key end
    end
    self.provider_labels = labels
    return labels
end

--- Searches BookOrbit's metadata providers.
-- query: title, author, isbn (at least one).
-- opts: on_candidate(candidate) (optional; return false to stop early),
--   timeout (seconds, whole stream), media_kind (default "ebook").
-- Returns { candidates = {...}, providers = { {provider, outcome} },
--   complete = bool, stopped = bool } or nil, Error.
function Requests:search(query, opts)
    opts = opts or {}
    query = query or {}
    local has_query = false
    for _, field in ipairs({ "title", "author", "isbn" }) do
        if type(query[field]) == "string" and query[field]:match("%S") then has_query = true end
    end
    if not has_query then
        return nil, Errors.new("invalid_input", { message = "search needs a title, author or ISBN" })
    end

    local candidates, statuses, seen = {}, {}, {}
    local stopped_by_caller = false
    local parse_errors = 0
    local json = self.ctx.json

    local parser = Sse.new(function(event)
        if event.event == "provider-status" then
            local status = json:decode(event.data)
            if type(status) == "table" then table.insert(statuses, status) end
            return true
        end
        if event.event ~= "message" then return true end
        local candidate = json:decode(event.data)
        if type(candidate) ~= "table" or not candidate.provider or not candidate.providerId then
            parse_errors = parse_errors + 1
            return true
        end
        local key = tostring(candidate.provider) .. "\0" .. tostring(candidate.providerId)
        if seen[key] then return true end
        seen[key] = true
        table.insert(candidates, candidate)
        if opts.on_candidate and opts.on_candidate(candidate) == false then
            stopped_by_caller = true
            return false
        end
        return true
    end)

    local response, err = self.ctx.http:request({
        method = "GET",
        path = "/metadata-fetch/stream",
        auth = "key",
        accept = "text/event-stream",
        query = {
            title = query.title,
            author = query.author,
            isbn = query.isbn,
            mediaKind = opts.media_kind or "ebook",
            resultsPerProvider = Requests.RESULTS_PER_PROVIDER,
        },
        timeout = { block = opts.idle_timeout or Requests.SEARCH_IDLE_TIMEOUT, total = opts.timeout or Requests.SEARCH_TIMEOUT },
        sink = function(chunk)
            if not parser:feed(chunk) then return nil, "stopped" end
            return true
        end,
    })
    parser:finish()

    if not response then
        if stopped_by_caller then
            return { candidates = candidates, providers = statuses, complete = false, stopped = true }
        end
        -- A stream cut by the idle or total timeout still has whatever arrived.
        if err.kind == "timeout" and #candidates + #statuses > 0 then
            return { candidates = candidates, providers = statuses, complete = false, stopped = false, timed_out = true }
        end
        return nil, err
    end
    return { candidates = candidates, providers = statuses, complete = true, stopped = false, parse_errors = parse_errors }
end

---------------------------------------------------------------------------
-- Availability and submission
---------------------------------------------------------------------------

-- BookOrbit's limits, in bytes here, so never over them.
local function titleOf(record)
    local title = record.displayTitle or record.title or ""
    return #title > 500 and title:sub(1, 500):gsub("[\192-\255][\128-\191]*$", "") or title
end
local function within(text, limit)
    return type(text) == "string" and #text <= limit and text or nil
end

function Requests.outboxKey(candidate)
    return "request:" .. tostring(candidate.provider) .. ":" .. tostring(candidate.providerId)
end

-- The most telling record first: an ISBN finds the right book, the rest is for show.
local function bestFirst(records)
    local best, best_score = 1, -1
    for i, record in ipairs(records) do
        local score = ((record.isbn13 or record.isbn10) and 4 or 0) + (record.coverUrl and 2 or 0) + (record.publishedYear and 1 or 0)
        if score > best_score then best, best_score = i, score end
    end
    table.insert(records, 1, table.remove(records, best))
    return records
end

--- items: list of { title, author?, isbn13?, providerKey?, providerId? } (max 50).
-- Returns a list aligned with items of { ownedBookId, existingRequestId,
-- existingRequestStatus, alreadySubscribed }, or nil, Error.
function Requests:availability(items, media_kind)
    if #items > 50 then
        return nil, Errors.new("invalid_input", { message = "availability takes at most 50 items" })
    end
    local wire = {}
    for _, item in ipairs(items) do
        table.insert(wire, {
            title = item.title,
            author = item.author,
            isbn13 = item.isbn13,
            providerKey = item.providerKey,
            providerId = item.providerId,
            mediaKind = item.mediaKind or media_kind or "ebook",
        })
    end
    local body, err = self.ctx.http:call("POST", "/book-requests/availability", { auth = "key", body = { items = wire } })
    if not body then return nil, err end
    if type(body) ~= "table" then
        return nil, Errors.new("invalid_response", { message = "availability answer is not a list" })
    end
    return body
end

--- The same book as several providers describe it, once: { { candidate, others }, ... }
-- in the order the providers answered, led by the most complete record. At most 50, what availability() takes.
function Requests.group(candidates)
    local groups, by_key = {}, {}
    for _, candidate in ipairs(candidates) do
        local function fold(text) return (tostring(text or ""):lower():gsub("[%s%p]+", " "):gsub("^ ", ""):gsub(" $", "")) end
        local title = fold(titleOf(candidate))
        if title ~= "" then
            local key = title .. "\0" .. fold(candidate.authors and candidate.authors[1])
            if by_key[key] then
                table.insert(by_key[key].others, candidate)
            elseif #groups < 50 then
                by_key[key] = { candidate = candidate, others = {} }
                table.insert(groups, by_key[key])
            end
        end
    end
    for _, group in ipairs(groups) do
        local records = bestFirst({ group.candidate, unpack(group.others) })
        group.candidate, group.others = records[1], { unpack(records, 2) }
    end
    return groups
end

function Requests.availabilityItem(candidate)
    return {
        title = titleOf(candidate),
        author = candidate.authors and candidate.authors[1] or nil,
        isbn13 = candidate.isbn13,
        providerKey = candidate.provider,
        providerId = candidate.providerId,
    }
end

--- Marks groups with what the library and the reader's requests already hold: owned (a book
-- id), requested (by this reader), asked (by anyone). Any record of a book will do: the library
-- may have it under another ISBN. Returns false when BookOrbit couldn't say.
function Requests:checkGroups(groups)
    local wire, group_of = {}, {}
    local function add(group, record)
        if #wire == 50 then return end
        table.insert(wire, Requests.availabilityItem(record))
        table.insert(group_of, group)
    end
    for _, group in ipairs(groups) do
        add(group, group.candidate)
        group.requested = self.ctx.outbox:get(Requests.outboxKey(group.candidate)) ~= nil
    end
    for _, group in ipairs(groups) do
        for _, record in ipairs(group.others) do add(group, record) end
    end
    local known = #wire == 0 and {} or self:availability(wire)
    for i, state in ipairs(known or {}) do
        local group = group_of[i]
        group.owned = group.owned or state.ownedBookId
        group.requested = group.requested or state.alreadySubscribed
        group.asked = group.asked or state.existingRequestId
    end
    return known ~= nil
end

--- Availability for one search candidate.
function Requests:candidateAvailability(candidate)
    local list, err = self:availability({ Requests.availabilityItem(candidate) })
    if not list then return nil, err end
    return list[1]
end

--- Builds the POST /book-requests body from a search candidate, the way the
-- web request form does (metadataSources from the chosen candidate and others
-- describing the same book).
-- opts: note, preferred_formats, others (more candidates of the same book),
--   provider_labels ({ key = label }), language (a code; records of editions in
--   another language are left out, or their ISBNs would find those).
function Requests.buildSubmission(candidate, opts)
    opts = opts or {}
    local labels = opts.provider_labels or {}
    local sources = {}
    local list = { candidate }
    for _, other in ipairs(opts.others or {}) do
        if other.provider ~= candidate.provider or other.providerId ~= candidate.providerId then
            table.insert(list, other)
        end
    end
    local readable = {}
    for _, record in ipairs(list) do
        local code = Requests.languageCode(record.language)
        if not code or code == opts.language then table.insert(readable, record) end
    end
    list = bestFirst(#readable > 0 and readable or list)
    candidate = list[1]
    for index = 1, math.min(#list, Requests.MAX_METADATA_SOURCES) do
        local item = list[index]
        table.insert(sources, {
            providerKey = item.provider,
            providerId = tostring(item.providerId),
            providerLabel = labels[item.provider] or tostring(item.provider),
            isbn10 = item.isbn10,
            isbn13 = item.isbn13,
        })
    end
    local series_index = tonumber(candidate.seriesIndex) -- text, such as "2" or "1.5"
    local body = {
        mediaKind = "ebook",
        title = titleOf(candidate),
        subtitle = within(candidate.subtitle, 500),
        authors = candidate.authors,
        seriesName = within(candidate.seriesName, 500),
        seriesIndex = series_index and series_index >= 0 and series_index % 1 == 0 and series_index or nil,
        isbn10 = candidate.isbn10,
        isbn13 = candidate.isbn13,
        publishedYear = candidate.publishedYear,
        language = opts.language,
        coverUrl = within(candidate.coverUrl, 2048) and candidate.coverUrl:match("^https?://") and candidate.coverUrl or nil,
        providerKey = candidate.provider,
        providerId = tostring(candidate.providerId),
        metadataSources = sources,
        preferredFormats = opts.preferred_formats or { "epub" },
        note = opts.note,
    }
    return body
end

--- Files a request. Returns { request = item, subscribed = bool } or nil, Error.
-- With opts.queue_if_offline, a transient failure queues the request in the
-- outbox; replay is idempotent (it checks availability first).
function Requests:submit(candidate, opts)
    opts = opts or {}
    if not (candidate.title or candidate.displayTitle) then
        return nil, Errors.new("invalid_input", { message = "candidate has no title" })
    end
    opts.language = opts.language or self:languageChoices({ candidate, unpack(opts.others or {}) })[1]
    if not opts.provider_labels then opts.provider_labels = self:providers() or {} end
    local body = Requests.buildSubmission(candidate, opts)
    if opts.choose_for then body.selfServe, body.targetLibraryId = true, opts.choose_for end
    local result, err = self.ctx.http:call("POST", "/book-requests", { auth = "key", body = body })
    if result then
        Requests.decorate(result.request)
        self:rememberItem(result.request)
        return result
    end
    if err.transient and opts.queue_if_offline then
        self.ctx.outbox:enqueue("request", Requests.outboxKey(candidate), { body = body })
        return { queued = true, error = err }
    end
    if opts.choose_for and err.kind == "forbidden" then self:checkRight("choose", err) end
    return nil, err
end

--- Outbox handler: re-submits a queued request unless it already exists.
function Requests:replay(item)
    local body = item.body
    local availability = self:availability({ {
        title = body.title, author = body.authors and body.authors[1], isbn13 = body.isbn13,
        providerKey = body.providerKey, providerId = body.providerId,
    } })
    if availability and availability[1] then
        local found = availability[1]
        if found.ownedBookId or (found.existingRequestId and found.alreadySubscribed) then
            return "dropped"
        end
    end
    local result, err = self.ctx.http:call("POST", "/book-requests", { auth = "key", body = body })
    if not result then return nil, err end
    self:rememberItem(Requests.decorate(result.request))
    return true
end

---------------------------------------------------------------------------
-- Listing and status
---------------------------------------------------------------------------

--- params: page, limit, status, sortBy (createdAt|title|status...), sortDir, includeDismissed.
-- Returns { items, total } with items decorated, or nil, Error.
function Requests:list(params)
    params = params or {}
    local query = {
        page = params.page or 1,
        limit = params.limit or 20,
        status = params.status,
        mediaKind = params.mediaKind,
        sortBy = params.sortBy or "createdAt",
        sortDir = params.sortDir or "desc",
        includeDismissed = params.includeDismissed and "true" or nil,
    }
    local body, err = self.ctx.http:call("GET", "/book-requests", { auth = "key", query = query })
    if not body then return nil, err end
    for _, item in ipairs(body.items or {}) do Requests.decorate(item) end
    return body
end

function Requests:get(id)
    local body, err = self.ctx.http:call("GET", "/book-requests/" .. tostring(id), { auth = "key" })
    if not body then return nil, err end
    return Requests.decorate(body)
end

function Requests:summary()
    return self.ctx.http:call("GET", "/book-requests/summary", { auth = "key" })
end

--- Cancels the user's own request, for everyone who joined it, or leaves one they joined.
-- Files already imported stay (deleteFiles = false).
function Requests:cancel(id)
    local body, err = self.ctx.http:call("POST", "/book-requests/" .. tostring(id) .. "/cancel", {
        auth = "key", body = { deleteFiles = false },
    })
    if not body and err.code == "BOOK_REQUEST_ACTION_FORBIDDEN" then
        body, err = self.ctx.http:call("DELETE", "/book-requests/" .. tostring(id) .. "/subscription", { auth = "key" })
    end
    if not body then return nil, err end
    return Requests.decorate(body)
end

--- Hides a request from the user's own list.
function Requests:dismiss(id)
    return self.ctx.http:call("POST", "/book-requests/" .. tostring(id) .. "/dismiss", { auth = "key" })
end

---------------------------------------------------------------------------
-- What this account may do besides asking
---------------------------------------------------------------------------

--- { approve, choose, me = the user's id }, as BookOrbit last said. Empty until it has.
function Requests:rights() return self.ctx.store:ns("requests").rights or {} end

--- user: what Auth:validateKey returned.
function Requests:setRights(user)
    self.ctx.store:ns("requests").rights = { approve = user.rights.approve, choose = user.rights.choose, me = user.id }
    self.ctx.store:markDirty()
end

---------------------------------------------------------------------------
-- Approving, and choosing a copy
---------------------------------------------------------------------------

--- What `item` waits for this reader to do: "approve", "choose", "review" or nil.
function Requests:task(item)
    local rights = self:rights()
    local mine = rights.choose and rights.me and (item.fulfillerUserId or item.userId) == rights.me
    if not (rights.approve or mine) then return nil end
    if item.status == "pending" then return rights.approve and "approve" or nil end
    if item.status == "approved" or item.status == "failed" then return "choose" end
    return item.status == "needs_review" and "review" or nil
end

--- A call that needs a right. BookOrbit has the same routes for approvers and for people who handle
-- their own requests. A refusal asks again what the account may do; a right that is gone has code RIGHT_WITHDRAWN.
function Requests:handle(method, path, opts)
    local right = self:rights().approve and "approve" or "choose"
    opts = opts or {}
    opts.auth = "key"
    local body, err = self.ctx.http:call(method,
        (right == "approve" and "/admin/book-requests" or "/book-request-fulfilment") .. path, opts)
    if body then return body end
    if err.kind == "forbidden" then self:checkRight(right, err) end
    return nil, err
end

function Requests:checkRight(right, err)
    local user = self.ctx.auth:validateKey()
    if user then
        self:setRights(user)
        self.ctx.store:save()
    end
    if not self:rights()[right] then err.code = "RIGHT_WITHDRAWN" end
end

local function change(self, item, path, opts)
    local body, err = self:handle("POST", "/" .. item.id .. path, opts)
    return body and Requests.decorate(body), err
end

--- Everybody's requests that wait for someone, oldest first.
function Requests:queue()
    local body, err = self:handle("GET", "", { query = {
        view = "needs_action", selfServe = "false", sortBy = "createdAt", sortDir = "asc", limit = Requests.POLL_LIMIT,
    } })
    return body and body.items or nil, err
end

--- Where a book can go: { { id, name }, ... }, BookOrbit's own choice first, and whether it has one.
function Requests:libraries(media_kind)
    local all, err = self.ctx.http:call("GET", "/libraries", { auth = "key" })
    if not all then return nil, err end
    local defaults
    defaults, err = self.ctx.http:call("GET", "/book-requests/default-destinations", { auth = "key" })
    if not defaults then return nil, err end
    local libraries, has_default = {}, false
    for _, library in ipairs(all) do
        local default = library.id == (defaults[media_kind or "ebook"] or {}).libraryId
        has_default = has_default or default
        if default or not library.readOnly then
            table.insert(libraries, default and 1 or #libraries + 1, { id = library.id, name = library.name })
        end
    end
    return libraries, has_default
end

function Requests:approve(item, library_id)
    return change(self, item, "/approve", { body = { targetLibraryId = library_id } })
end

function Requests:decline(item, reason)
    return change(self, item, "/reject", { body = { decisionNote = reason ~= "" and reason or self.ctx.json.null } })
end

--- What BookOrbit found for a request, best first, asking its sources again. title: search for this instead.
-- Returns its answer (docs/bookorbit-api.md), with tried = { [indexerId .. title] = true }.
function Requests:copies(item, title)
    local path, found, err = "/" .. item.id .. "/releases"
    local timeout = { block = Requests.COPIES_TIMEOUT, total = Requests.COPIES_TIMEOUT }
    if title and title ~= item.title then -- the request's ISBN would find the old title
        found, err = self:handle("POST", path .. "/search", { timeout = timeout, body = { title = title, isbn = self.ctx.json.null } })
    else
        found, err = self:handle("GET", path, { timeout = timeout, query = { refresh = "true" } })
    end
    if not found then return nil, err end
    found.tried = {}
    if item.download then
        for _, attempt in ipairs(self:handle("GET", "/" .. item.id .. "/attempts") or {}) do
            found.tried[tostring(attempt.indexerId) .. tostring(attempt.releaseTitle)] = true
        end
    end
    for _, copy in ipairs(found.releases) do copy.tried = found.tried[copy.indexerId .. copy.title] end
    return found
end

function Requests:choose(item, copy)
    return change(self, item, "/grab", {
        body = { indexerId = copy.indexerId, releaseGuid = copy.guid },
        timeout = { block = Requests.COPIES_TIMEOUT, total = Requests.COPIES_TIMEOUT }, -- the server fetches from the source first
    })
end

--- What arrived, compared with what was asked for.
function Requests:review(item) return self:handle("GET", "/" .. item.id .. "/review") end
function Requests:keep(item) return change(self, item, "/force-file") end
function Requests:discard(item) return change(self, item, "/discard-import") end

local function sizeText(bytes)
    if bytes >= 1e9 then return ("%.1f GB"):format(bytes / 1e9) end
    if bytes >= 1e7 then return ("%d MB"):format(bytes / 1e6) end
    if bytes >= 1e6 then return ("%.1f MB"):format(bytes / 1e6) end
    return ("%d KB"):format(math.max(1, bytes / 1e3))
end

--- A found copy in words: the facts that follow the source's name in the list, and a sentence for each part of its score.
function Requests.describeCopy(copy)
    local reasons, match, isbn = {}, 0, false
    for _, reason in ipairs(copy.reasons or {}) do
        reasons[reason.code] = reason
        if reason.code:find("Match$") then
            match = match + reason.points
            isbn = isbn or reason.code == "isbnMatch"
        end
    end
    local right_book = match >= 40 -- of 61; a title that agrees alone gives 43
    local size = tonumber(copy.sizeBytes) and copy.sizeBytes > 0 and sizeText(copy.sizeBytes)
    local formats = {}
    for i, format in ipairs(copy.formats or {}) do formats[i] = format:upper() end
    local format = #formats > 0 and table.concat(formats, ", ", 1, math.min(3, #formats)) .. (#formats > 3 and " +" .. #formats - 3 or "")
    local language = Requests.languageCode(copy.language)
    local warning = copy.tried and "Already tried"
        or copy.vipOnly and "Needs a paid account"
        or not right_book and "Probably another book"
        or reasons.suspiciousSize and "Unlikely size"
        or reasons.likelySeveralBooks and "May be several books"
        or copy.abridged and "Abridged"
        or copy.seeders and copy.seeders < 5 and "Few people share it"
        or not language and "Language not stated"

    local facts = { format or "Format not stated" }
    if size then table.insert(facts, size) end
    if warning then table.insert(facts, warning) end

    local sentences = {}
    local function say(condition, text, ...)
        if condition then table.insert(sentences, select("#", ...) > 0 and text:format(...) or text) end
    end
    say(copy.tried, "BookOrbit already tried this copy.")
    say(isbn and right_book, "The ISBN matches.")
    say(not isbn and right_book, reasons.authorMatch and "The title and author match." or "The title matches.")
    say(not right_book, "The title doesn't match well.")
    say(#formats < 2, format and "The format is " .. format .. "." or "The format isn't stated.")
    say(#formats > 1, "The formats are " .. table.concat(formats, ", ") .. ".")
    local spoken_size = size and size:gsub(" ", "\u{00A0}") -- no line break inside
    say(size and reasons.suspiciousSize, "%s is an unlikely size for a book.", spoken_size)
    say(size and not reasons.suspiciousSize, "%s is a normal size for a book.", spoken_size)
    say(not size, "The size isn't stated.")
    say(reasons.likelySeveralBooks, "With %s files it may be several books.", copy.fileCount or "many")
    say(copy.abridged, "It's abridged.")
    say(language, "It's in %s.", language and Requests.languageName(language))
    say(not language, "The language isn't stated.")
    say(copy.seeders, copy.seeders == 1 and "1\u{00A0}person shares it." or "%d\u{00A0}people share it.", copy.seeders)
    say(copy.vipOnly, "The source only gives it to paid accounts.")
    return table.concat(facts, " · "), table.concat(sentences, " ")
end

--- Whether an error means someone else, or BookOrbit itself, moved the request on.
function Requests.moved(err)
    return err.kind == "not_found" or err.code == "BOOK_REQUEST_NOT_PENDING" or err.code == "BOOK_REQUEST_STALE_TRANSITION"
        or err.kind == "invalid_request" and not err.code
end

---------------------------------------------------------------------------
-- Change detection for the sync triggers
---------------------------------------------------------------------------

function Requests:known()
    local state = self.ctx.store:ns("requests")
    if type(state.items) ~= "table" then state.items = {} end
    return state.items
end

function Requests:rememberItem(item)
    if type(item) ~= "table" or not item.id then return end
    local known = self:known()
    local key = tostring(item.id)
    local previous = known[key] or {}
    known[key] = {
        status = item.status,
        updatedAt = item.updatedAt,
        handled = previous.handled,
        title = item.title,
    }
    self.ctx.store:markDirty()
end

--- Polls the first page of the user's requests (there is no updatedSince
-- filter, so changes are found by comparing with the last poll).
-- Returns { items, changed = { item... }, fulfilled = { item... } } or nil, Error.
-- `fulfilled` lists requests that became available and were not yet handled:
-- download fulfilled_book_id, then call markHandled(id).
function Requests:poll()
    local page, err = self:list({ limit = Requests.POLL_LIMIT, sortBy = "createdAt", sortDir = "desc" })
    if not page then return nil, err end
    local known = self:known()
    local state = self.ctx.store:ns("requests")
    if not self.ctx.store:ns("settings").request_languages then
        local prefs = self.ctx.http:call("GET", "/user-preferences/book-requests", { auth = "key" })
        if prefs then state.default_language = Requests.languageCode((prefs.settings or {}).defaultLanguage) end
    end
    -- The first poll on a device only learns what exists: requests fulfilled
    -- before Margin was set up are not downloaded wholesale.
    local seeding = not state.seeded
    local changed, fulfilled = {}, {}
    for _, item in ipairs(page.items or {}) do
        local key = tostring(item.id)
        local previous = known[key]
        if not previous or previous.status ~= item.status or previous.updatedAt ~= item.updatedAt then
            table.insert(changed, item)
        end
        self:rememberItem(item)
        if item.fulfilled_book_id and not known[key].handled then
            if seeding and not previous then
                known[key].handled = true
            else
                table.insert(fulfilled, item)
            end
        end
    end
    state.seeded = true
    self.ctx.store:markDirty()
    self.ctx.store:save()
    return { items = page.items or {}, total = page.total, changed = changed, fulfilled = fulfilled }
end

--- outcome: true, or "missing" when the reader's account has no such book.
function Requests:markHandled(id, outcome)
    local entry = self:known()[tostring(id)]
    if entry then
        entry.handled = outcome or true
        self.ctx.store:markDirty()
        self.ctx.store:save()
    end
end

--- Polls, then downloads every newly fulfilled book through the delivery
-- module (which applies the connectivity policy). Tries again at the next poll unless
-- that can't help: the book is in a library this reader can't see, or has no file to read. Returns the poll result plus
-- `downloads` = { { request_id, book_id, result | error } }.
function Requests:pollAndDeliver()
    local result, err = self:poll()
    if not result then return nil, err end
    result.downloads = {}
    for _, item in ipairs(result.fulfilled) do
        local download, download_err = self.ctx.delivery:downloadBook(item.fulfilled_book_id)
        table.insert(result.downloads, { request_id = item.id, book_id = item.fulfilled_book_id, result = download, error = download_err })
        if download or download_err.kind == "unsupported" then self:markHandled(item.id)
        elseif download_err.kind == "not_found" then self:markHandled(item.id, "missing") end
    end
    return result
end

return Requests
