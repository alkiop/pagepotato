--[[--
Book status, rating and review sync (POST /koreader/plugin/book-states).

Local values use KOReader's book summary shape: status (reading | complete |
abandoned), modified (YYYY-MM-DD), rating (1..5), note (review). Only changed
fields are sent; conflicts are settled by the server on calendar dates (a
same-day tie keeps the server's value).

Payload and "what changed" rules ported from the official plugin's
bookorbit_sidecar.lua (AGPL-3.0, (c) BookOrbit contributors).
]]

local States = {}
States.__index = States

States.BATCH = 200
States.ALLOWED = { reading = true, complete = true, abandoned = true }

function States.new(ctx)
    return setmetatable({ ctx = ctx }, States)
end

local function isDateOnly(value)
    return type(value) == "string" and value:match("^%d%d%d%d%-%d%d%-%d%d$") ~= nil
end

--- KOReader summary table -> normalised local state.
function States.normalizeSummary(summary)
    if type(summary) ~= "table" then summary = {} end
    local rating
    if type(summary.rating) == "number" and summary.rating >= 1 and summary.rating <= 5 then
        rating = math.floor(summary.rating)
    end
    local note = type(summary.note) == "string" and summary.note:sub(1, 10000) or nil
    return {
        status = States.ALLOWED[summary.status] and summary.status or nil,
        status_modified = isDateOnly(summary.modified) and summary.modified or nil,
        rating = rating,
        review_note = note,
    }
end

function States:bookState(hash)
    local books = self.ctx.store:ns("books")
    local book = books[hash]
    if type(book) ~= "table" then
        book = {}
        books[hash] = book
    end
    return book
end

--- Builds the wire entry for one book, or nil when nothing changed (unless
-- force_pull, which sends just the hash so the server answers with its state).
function States.buildPayload(hash, book, summary, force_pull)
    local status_changed = summary.status ~= nil
        and (book.statusSyncedKnown ~= true or summary.status ~= book.statusSynced)

    local rating_known = book.ratingSyncedKnown == true or book.ratingSynced ~= nil
    local rating_changed = false
    if summary.rating ~= nil then
        rating_changed = not rating_known or summary.rating ~= book.ratingSynced
    elseif rating_known and book.ratingSynced ~= nil then
        rating_changed = true
    end

    local review_known = book.reviewSyncedKnown == true or book.reviewSyncedNote ~= nil
    local review_changed = false
    if summary.review_note ~= nil then
        review_changed = not review_known or summary.review_note ~= book.reviewSyncedNote
    elseif review_known and book.reviewSyncedNote ~= nil then
        review_changed = true
    end

    if not status_changed and not rating_changed and not review_changed then
        return force_pull and { hash = hash } or nil
    end
    local payload = { hash = hash }
    if status_changed then
        payload.status = summary.status
        payload.statusModified = summary.status_modified
    end
    if rating_changed then
        if summary.rating ~= nil then payload.rating = summary.rating else payload.ratingCleared = true end
        payload.statusModified = payload.statusModified or summary.status_modified
    end
    if review_changed then
        if summary.review_note ~= nil then payload.reviewNote = summary.review_note else payload.reviewCleared = true end
        payload.reviewModified = summary.status_modified
    end
    return payload
end

--- Server result -> the state the device should hold (nil when the server
-- reported nothing usable).
function States.fromServerResult(result)
    if type(result) ~= "table" then return nil end
    local has_status = result.statusSet == true and States.ALLOWED[result.status] == true
    local has_rating = type(result.ratingSet) == "boolean"
    local has_review = type(result.reviewNoteSet) == "boolean"
    if not has_status and not has_rating and not has_review then return nil end
    return {
        status_known = has_status,
        status = has_status and result.status or nil,
        status_modified = has_status and type(result.statusUpdatedAt) == "string" and result.statusUpdatedAt:sub(1, 10) or nil,
        rating_known = has_rating,
        rating = has_rating and result.ratingSet and type(result.rating) == "number" and math.floor(result.rating) or nil,
        review_known = has_review,
        review_note = has_review and result.reviewNoteSet and result.reviewNote or nil,
    }
end

local function remember(book, state)
    if state.status_known then
        book.statusSyncedKnown = true
        book.statusSynced = state.status
        book.statusSyncedModified = state.status_modified
    end
    if state.rating_known then
        book.ratingSyncedKnown = true
        book.ratingSynced = state.rating
    end
    if state.review_known then
        book.reviewSyncedKnown = true
        book.reviewSyncedNote = state.review_note
    end
end

--- Uploads changed states.
-- items: list of { hash, summary (KOReader summary table), force_pull }.
-- Returns { [hash] = server state (see fromServerResult) }, unmatched list; or nil, Error.
-- The caller writes returned states back into the book (sidecar or open book).
function States:upload(items)
    local entries = {}
    for _, item in ipairs(items) do
        local book = self:bookState(item.hash)
        local payload = States.buildPayload(item.hash, book, States.normalizeSummary(item.summary), item.force_pull)
        if payload then table.insert(entries, payload) end
    end
    local states, unmatched = {}, {}
    for start = 1, #entries, States.BATCH do
        local batch = {}
        for index = start, math.min(#entries, start + States.BATCH - 1) do table.insert(batch, entries[index]) end
        local body, err = self.ctx.http:call("POST", "/koreader/plugin/book-states", {
            auth = "ko", body = self.ctx.config:withDevice({ books = batch }),
        })
        if not body then return nil, err end
        for _, result in ipairs(body.results or {}) do
            local state = States.fromServerResult(result)
            if state then
                remember(self:bookState(result.hash), state)
                states[result.hash] = state
            end
        end
        for _, hash in ipairs(body.unmatched or {}) do table.insert(unmatched, hash) end
    end
    self.ctx.store:markDirty()
    self.ctx.store:save()
    return states, unmatched
end

return States
