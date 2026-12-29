--[[--
Reading sessions: uploads KOReader's per-page reading events.

BookOrbit builds reading sessions server-side from the rows of KOReader's
statistics database (`page_stat_data`), so the client only uploads events
after a per-book watermark, in batches of 500 (docs/bookorbit-api.md, 3.6).
Re-sends are deduplicated by the server.

Batch and watermark rules are ported from the official plugin's sweep and
bookorbit_state.lua applyStatsAck (AGPL-3.0, (c) BookOrbit contributors). The
events themselves come from an injected reader (see koreader_adapter.lua's
statistics reader), so this module runs under plain busted.
]]

local Errors = require("apps/margin/bookorbit/errors")

local Stats = {}
Stats.__index = Stats

Stats.BATCH = 500
Stats.MAX_BATCHES_PER_BOOK = 200
Stats.MAX_EVENT_SECONDS = 86400

function Stats.new(ctx)
    return setmetatable({ ctx = ctx }, Stats)
end

function Stats:bookState(hash)
    local books = self.ctx.store:ns("books")
    local book = books[hash]
    if type(book) ~= "table" then
        book = {}
        books[hash] = book
    end
    return book
end

local function cleanEvents(events)
    local clean = {}
    for _, event in ipairs(events or {}) do
        local start = math.floor(tonumber(event.startTime) or 0)
        local total = math.floor(tonumber(event.totalPages) or 0)
        if start >= 1 and total >= 1 then
            table.insert(clean, {
                page = math.max(0, math.floor(tonumber(event.page) or 0)),
                startTime = start,
                durationSeconds = math.min(Stats.MAX_EVENT_SECONDS, math.max(0, math.floor(tonumber(event.durationSeconds) or 0))),
                totalPages = total,
            })
        end
    end
    return clean
end

--- Applies one acknowledged batch to the watermark. A full batch may have been
-- cut inside a one-second group, so the watermark backs off a second and the
-- rest comes next round (duplicates are server-side no-ops).
-- `rows` are as read, before cleaning, so dropped rows do not make a full batch
-- look like the last one.
-- Returns true when another batch should follow.
function Stats.applyAck(book, rows, body, hash, batch_size, old_watermark)
    local server_watermark = old_watermark
    for _, result in ipairs(body.results or {}) do
        if result.hash == hash and result.watermark then server_watermark = result.watermark end
    end
    if #rows == batch_size then
        local next_watermark = (tonumber(rows[#rows].startTime) or 0) - 1
        if next_watermark <= old_watermark then next_watermark = server_watermark end
        book.statsWatermark = next_watermark
        return true
    end
    book.statsWatermark = server_watermark
    return false
end

--- Reads the next batch, stepping over full batches without one usable row
-- (they would otherwise hold the watermark back forever).
-- Returns the clean events and the rows they came from.
function Stats:nextBatch(book, read_events)
    for _ = 1, Stats.MAX_BATCHES_PER_BOOK do
        local watermark = book.statsWatermark or 0
        local rows = read_events(watermark, Stats.BATCH) or {}
        local events = cleanEvents(rows)
        if #events > 0 or #rows < Stats.BATCH then return events, rows end
        book.statsWatermark = math.max(watermark + 1, (tonumber(rows[#rows].startTime) or 0) - 1)
        self.ctx.store:markDirty()
    end
    return {}, {}
end

--- Uploads one book's new events.
-- opts: hash, read_events(watermark, limit) -> events
--   (each { page, startTime, durationSeconds, totalPages }), book_file_id (optional).
-- Returns { uploaded = n, batches = n } or nil, Error (unmatched books give
-- Error{kind = "not_found", reason = "unmatched"}).
function Stats:upload(opts)
    local hash = opts.hash
    local book = self:bookState(hash)
    -- Pages from before this account came to the device are someone else's.
    book.statsWatermark = math.max(book.statsWatermark or 0, self.ctx.store:ns("account").since or 0)
    local uploaded, batches = 0, 0
    for _ = 1, Stats.MAX_BATCHES_PER_BOOK do
        local events, rows = self:nextBatch(book, opts.read_events)
        if #events == 0 then break end
        local watermark = book.statsWatermark or 0
        local upload = { hash = hash, events = events }
        if opts.book_file_id then upload.bookFileId = opts.book_file_id end
        local body, err = self.ctx.http:call("POST", "/koreader/plugin/page-stats", {
            auth = "ko", body = self.ctx.config:withDevice({ books = { upload } }),
        })
        if not body then
            self.ctx.store:markDirty()
            return nil, err
        end
        for _, unmatched in ipairs(body.unmatched or {}) do
            if unmatched == hash then
                book.unmatched = true
                self.ctx.store:markDirty()
                return nil, Errors.new("not_found", { reason = "unmatched" })
            end
        end
        uploaded = uploaded + #events
        batches = batches + 1
        local more = Stats.applyAck(book, rows, body, hash, Stats.BATCH, watermark)
        self.ctx.store:markDirty()
        if not more then break end
    end
    self.ctx.store:save()
    return { uploaded = uploaded, batches = batches }
end

--- End-of-sweep marker: tells the server a full sync finished.
function Stats:sweepComplete(counts)
    counts = counts or {}
    return self.ctx.http:call("POST", "/koreader/plugin/sweeps", {
        auth = "ko",
        body = self.ctx.config:withDevice({
            booksMatched = counts.books_matched or 0,
            pageStatsUploaded = counts.page_stats or 0,
            annotationsUpserted = counts.annotations or 0,
        }),
    })
end

return Stats
