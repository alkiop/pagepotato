--[[--
Sync orchestration: what happens on book open, book close and "Sync now".

Order follows the official plugin's coordinator and sweep (docs/bookorbit-api.md
section 4):
- open:  progress check (-> "jump?" decision), pending highlights, exchange
- close: progress push (queued when offline), exchange, states, page stats
- sweep: outbox replay, match-check, page stats, exchanges, states, bulk
         progress, request poll and delivery, sweep marker

Local book data comes from an injected `local_books` provider so this module
has no KOReader requires:

    local_books.list() -> { { hash = "...", title, authors, last_open }, ... }
    local_books.snapshot(hash) -> {
        annotations = raw KOReader list, apply = function(to_apply) (optional),
        keys_complete, sidecar_state, summary = KOReader summary table,
        read_events = function(watermark, limit), progress = { percentage,
        progress, timestamp } (optional) }
]]

local Errors = require("apps/margin/bookorbit/errors")

local Sync = {}
Sync.__index = Sync

Sync.MATCH_BATCH = 500

function Sync.new(ctx)
    return setmetatable({ ctx = ctx }, Sync)
end

local function online(ctx)
    return not ctx.network or not ctx.network.isOnline or ctx.network.isOnline()
end

function Sync:bookState(hash)
    local books = self.ctx.store:ns("books")
    if type(books[hash]) ~= "table" then books[hash] = {} end
    return books[hash]
end

--- POST /koreader/plugin/match-check in batches of 500.
-- candidates (optional): { [hash] = { title, authors, last_open } } helps the
-- server match files it does not know by hash.
-- Returns { matched = { [hash] = { bookId, bookFileId, positionCompatible } },
-- unmatched = { hash... }, library_version } or nil, Error.
function Sync:matchCheck(hashes, candidates)
    local matched, unmatched = {}, {}
    local version
    local valid = {}
    for _, hash in ipairs(hashes) do
        if type(hash) == "string" and #hash == 32 and hash:match("^%x+$") then table.insert(valid, hash) end
    end
    for start = 1, #valid, Sync.MATCH_BATCH do
        local batch, books = {}, candidates and {} or nil
        for index = start, math.min(#valid, start + Sync.MATCH_BATCH - 1) do
            local hash = valid[index]
            table.insert(batch, hash)
            if books then
                local cand = candidates[hash] or {}
                table.insert(books, {
                    hash = hash,
                    title = type(cand.title) == "string" and cand.title:sub(1, 500) or nil,
                    authors = type(cand.authors) == "string" and cand.authors:sub(1, 1000) or nil,
                    lastOpen = tonumber(cand.last_open),
                    source = cand.source,
                })
            end
        end
        local body, err = self.ctx.http:call("POST", "/koreader/plugin/match-check", {
            auth = "ko", body = self.ctx.config:withDevice({ hashes = batch, books = books }),
        })
        if not body then return nil, err end
        version = body.libraryVersion or version
        local found = {}
        for _, match in ipairs(body.matches or {}) do
            found[match.hash] = true
            matched[match.hash] = {
                bookId = match.bookId, bookFileId = match.bookFileId,
                positionCompatible = match.positionCompatible ~= false,
            }
            local book = self:bookState(match.hash)
            book.bookId = match.bookId
            book.bookFileId = match.bookFileId
            book.unmatched = nil
            book.positionIncompatible = match.positionCompatible == false or nil
        end
        for _, hash in ipairs(batch) do
            if not found[hash] then
                table.insert(unmatched, hash)
                self:bookState(hash).unmatched = true
            end
        end
    end
    local state = self.ctx.store:ns("sync")
    state.library_version = version or state.library_version
    self.ctx.store:markDirty()
    self.ctx.store:save()
    return { matched = matched, unmatched = unmatched, library_version = version }
end

--- Book opened. local_state as in progress.lua compare(); opts.annotations and
-- opts.apply run the highlight exchange when the server has changes pending.
-- Returns { progress = decision | nil, progress_error, annotations = result |
-- nil, annotations_error }.
function Sync:onBookOpen(hash, local_state, opts)
    opts = opts or {}
    local ctx = self.ctx
    local result = {}
    if not online(ctx) then
        result.offline = true
        return result
    end
    result.progress, result.progress_error = ctx.progress:check(hash, local_state or {})
    local conflict = ctx.progress:conflicts()[hash]
    if conflict and result.progress then
        result.progress.conflict = conflict
        ctx.progress:clearConflict(hash)
    end
    if opts.annotations then
        local pending = ctx.capabilities:supports("annotationPendingBooks") and ctx.annotations:pending({ hash })
        if not pending or pending[hash] or opts.force_exchange then
            result.annotations, result.annotations_error = ctx.annotations:exchange({
                hash = hash, annotations = opts.annotations, apply = opts.apply,
                keys_complete = opts.keys_complete, sidecar_state = opts.sidecar_state,
            })
        end
    end
    ctx.store:save()
    return result
end

--- Book closed (or device suspending with a book open).
-- snap: hash, percentage, progress, timestamp, annotations, apply, summary,
-- read_events, keys_complete, sidecar_state.
-- Progress is pushed or queued; the rest runs when online, otherwise the book
-- is marked for the next sweep (its data stays in the sidecar and the
-- statistics database, so nothing is lost).
function Sync:onBookClose(snap)
    local ctx = self.ctx
    local report = {}
    if snap.percentage then
        report.progress, report.progress_error = ctx.progress:pushOrQueue(snap.hash, snap.percentage, snap.progress, snap.timestamp)
    end
    if not online(ctx) then
        self:bookState(snap.hash).needs_sync = true
        ctx.store:markDirty()
        ctx.store:save()
        report.offline = true
        return report
    end
    report.book = self:syncBook(snap.hash, snap)
    return report
end

--- Exchange, states and page stats for one book.
function Sync:syncBook(hash, snap)
    local ctx = self.ctx
    local report = {}
    if snap.annotations then
        report.annotations, report.annotations_error = ctx.annotations:exchange({
            hash = hash, annotations = snap.annotations, apply = snap.apply,
            keys_complete = snap.keys_complete, sidecar_state = snap.sidecar_state,
        })
        if report.annotations_error and Errors.isAuth(report.annotations_error) then return report end
    end
    if snap.summary then
        report.states, report.states_error = ctx.states:upload({ { hash = hash, summary = snap.summary } })
    end
    if snap.read_events then
        report.stats, report.stats_error = ctx.stats:upload({
            hash = hash, read_events = snap.read_events, book_file_id = self:bookState(hash).bookFileId,
        })
    end
    local failed = report.annotations_error or report.states_error or report.stats_error
    self:bookState(hash).needs_sync = failed and true or nil
    ctx.store:markDirty()
    ctx.store:save()
    return report
end

--- Full sync ("Sync now", wake, the 30-minute timer).
-- opts.manual: retry blocked outbox entries; opts.deliver (default true):
-- download newly fulfilled requests.
-- Returns a report table, or nil, Error when the sync could not start.
function Sync:sweep(opts)
    opts = opts or {}
    local ctx = self.ctx
    if not online(ctx) then return nil, Errors.new("network", { message = "offline" }) end
    local missing, cap_err = ctx.capabilities:missingRequired()
    if not missing then return nil, cap_err end
    if #missing > 0 then
        return nil, Errors.new("unsupported", { message = "Update BookOrbit: missing " .. table.concat(missing, ", ") })
    end

    local report = { counts = { books_matched = 0, page_stats = 0, annotations = 0 }, errors = {} }
    report.outbox = ctx.outbox:drain({ manual = opts.manual })
    if report.outbox.stopped_by then return nil, report.outbox.stopped_by end

    local local_books = ctx.local_books
    if local_books then
        local list = local_books.list() or {}
        local hashes, candidates = {}, {}
        for _, info in ipairs(list) do
            table.insert(hashes, info.hash)
            candidates[info.hash] = { title = info.title, authors = info.authors, last_open = info.last_open, source = "file" }
        end
        local matched, match_err = self:matchCheck(hashes, candidates)
        if not matched then return nil, match_err end
        report.unmatched = matched.unmatched
        local progress_items = {}
        local state_items = {}
        for _, info in ipairs(list) do
            local match = matched.matched[info.hash]
            if match then
                report.counts.books_matched = report.counts.books_matched + 1
                local snap = local_books.snapshot(info.hash) or {}
                local errors_before = #report.errors
                if snap.read_events then
                    local stats, err = ctx.stats:upload({ hash = info.hash, read_events = snap.read_events, book_file_id = match.bookFileId })
                    if stats then report.counts.page_stats = report.counts.page_stats + stats.uploaded
                    else table.insert(report.errors, { hash = info.hash, phase = "stats", error = err }) end
                    if err and Errors.isAuth(err) then return nil, err end
                end
                if snap.annotations and match.positionCompatible then
                    local ann, err = ctx.annotations:exchange({
                        hash = info.hash, annotations = snap.annotations, apply = snap.apply,
                        keys_complete = snap.keys_complete, sidecar_state = snap.sidecar_state,
                    })
                    if ann then report.counts.annotations = report.counts.annotations + ann.uploaded
                    else table.insert(report.errors, { hash = info.hash, phase = "annotations", error = err }) end
                    if err and Errors.isAuth(err) then return nil, err end
                end
                if snap.summary then
                    table.insert(state_items, { hash = info.hash, summary = snap.summary, force_pull = opts.manual })
                end
                local position = snap.progress
                local book = self:bookState(info.hash)
                if position and position.percentage and (position.timestamp or 0) > (book.progressPushedAt or 0) then
                    table.insert(progress_items, {
                        hash = info.hash, percentage = position.percentage,
                        progress = position.progress, timestamp = position.timestamp,
                    })
                end
                -- A book whose stats or highlights failed stays marked for the next sweep.
                book.needs_sync = #report.errors > errors_before or nil
            end
        end
        if #state_items > 0 then
            local states, err = ctx.states:upload(state_items)
            report.states = states
            if not states then table.insert(report.errors, { phase = "states", error = err }) end
        end
        if #progress_items > 0 then
            local pushed, err = ctx.progress:pushBulk(progress_items)
            if pushed then
                for _, item in ipairs(progress_items) do
                    if pushed.accepted[item.hash] then self:bookState(item.hash).progressPushedAt = item.timestamp end
                end
            else
                table.insert(report.errors, { phase = "progress", error = err })
            end
        end
    end

    -- After this device's reading is up, so the answer includes it.
    report.goals, report.goals_error = ctx.goals:refresh()

    if ctx.config:hasKey() then
        report.user = ctx.auth:validateKey()
        if report.user then ctx.requests:setRights(report.user) end
        if opts.deliver == false then
            report.requests, report.requests_error = ctx.requests:poll()
        else
            report.requests, report.requests_error = ctx.requests:pollAndDeliver()
        end
    end

    report.sweep, report.sweep_error = ctx.stats:sweepComplete(report.counts)
    local state = ctx.store:ns("sync")
    state.last_sync_at = ctx.clock.now()
    ctx.store:markDirty()
    ctx.store:save()
    return report
end

return Sync
