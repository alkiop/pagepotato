-- luacheck: std +busted
local Build = require("helpers/build")
local FakeTransport = require("helpers/fake_transport")
local States = require("apps/margin/bookorbit/states")

local HASH = string.rep("12", 16)

-- A fake statistics table: events sorted by start time, like page_stat_data.
local function eventSource(count, start)
    local events = {}
    for i = 1, count do
        table.insert(events, { page = i % 300 + 1, startTime = start + i, durationSeconds = 30, totalPages = 300 })
    end
    return function(watermark, limit)
        local out = {}
        for _, event in ipairs(events) do
            if event.startTime > watermark then
                table.insert(out, event)
                if #out == limit then break end
            end
        end
        return out
    end
end

describe("Margin BookOrbit reading sessions", function()
    local fake, svc, uploads

    before_each(function()
        fake = FakeTransport.new()
        Build.withCapabilities(fake)
        uploads = {}
        fake:on("POST", "/api/v1/koreader/plugin/page%-stats", function(req)
            local book = req.body.books[1]
            table.insert(uploads, book)
            local last = book.events[#book.events].startTime
            return { status = 200, body = { results = { { hash = book.hash, accepted = #book.events, duplicates = 0, watermark = last } }, unmatched = {} } }
        end)
        svc = Build.service({ transport = fake })
    end)

    it("uploads events after the watermark in batches of 500", function()
        local read = eventSource(1200, 1700000000)
        local result = assert(svc.stats:upload({ hash = HASH, read_events = read, book_file_id = 9 }))
        assert.are.equal(3, #uploads)
        assert.are.equal(500, #uploads[1].events)
        assert.are.equal(9, uploads[1].bookFileId)
        -- A full batch backs the watermark off one second, so one event repeats.
        assert.are.equal(1700000000 + 500, uploads[2].events[1].startTime)
        assert.is_true(result.uploaded >= 1200)
        assert.are.equal(1700000000 + 1200, svc.stats:bookState(HASH).statsWatermark)
        -- Nothing new: nothing sent.
        assert(svc.stats:upload({ hash = HASH, read_events = read }))
        assert.are.equal(3, #uploads)
    end)

    it("clamps event fields to what the server accepts", function()
        local result = assert(svc.stats:upload({ hash = HASH, read_events = function(watermark)
            if watermark > 0 then return {} end
            return { { page = 1, startTime = 1700000001, durationSeconds = 999999, totalPages = 10 },
                { page = 2, startTime = 0, durationSeconds = 5, totalPages = 10 } }
        end }))
        assert.are.equal(1, result.uploaded)
        assert.are.equal(86400, uploads[1].events[1].durationSeconds)
    end)

    it("steps over full batches of unusable rows", function()
        local rows = {}
        for i = 1, 1100 do table.insert(rows, { page = 1, startTime = 1700000000 + i, durationSeconds = 1, totalPages = 0 }) end
        -- More than a whole batch within one second.
        for _ = 1, 600 do table.insert(rows, { page = 1, startTime = 1700005000, durationSeconds = 1, totalPages = 0 }) end
        for i = 1, 3 do table.insert(rows, { page = i, startTime = 1700010000 + i, durationSeconds = 1, totalPages = 9 }) end
        local function read(watermark, limit)
            local found = {}
            for _, row in ipairs(rows) do
                if row.startTime > watermark and #found < limit then table.insert(found, row) end
            end
            return found
        end
        local result = assert(svc.stats:upload({ hash = HASH, read_events = read }))
        assert.are.equal(3, result.uploaded)
        assert.are.equal(1700010003, svc.stats:bookState(HASH).statsWatermark)
    end)

    it("marks unmatched books", function()
        fake:replace("POST", "/api/v1/koreader/plugin/page%-stats", function()
            return { status = 200, body = { results = {}, unmatched = { HASH } } }
        end)
        local _, err = svc.stats:upload({ hash = HASH, read_events = eventSource(3, 1700000000) })
        assert.are.equal("unmatched", err.reason)
    end)

    it("sends the sweep-complete marker", function()
        fake:on("POST", "/api/v1/koreader/plugin/sweeps", function(req)
            return { status = 200, body = { ok = true, echo = req.body } }
        end)
        local body = assert(svc.stats:sweepComplete({ books_matched = 2, page_stats = 10, annotations = 1 }))
        assert.are.equal(2, body.echo.booksMatched)
        assert.are.equal(10, body.echo.pageStatsUploaded)
        assert.are.equal(1, body.echo.annotationsUpserted)
    end)
end)

describe("Margin BookOrbit status, rating and review", function()
    local fake, svc

    before_each(function()
        fake = FakeTransport.new()
        Build.withCapabilities(fake)
        fake:on("POST", "/api/v1/koreader/plugin/book%-states", function(req)
            local results = {}
            for _, book in ipairs(req.body.books) do
                table.insert(results, {
                    hash = book.hash, statusSet = book.status ~= nil, status = book.status or "reading",
                    statusUpdatedAt = "2026-12-18T10:00:00Z",
                    ratingSet = book.rating ~= nil, rating = book.rating,
                    reviewNoteSet = book.reviewNote ~= nil, reviewNote = book.reviewNote,
                })
            end
            return { status = 200, body = { results = results, unmatched = {} } }
        end)
        svc = Build.service({ transport = fake })
    end)

    it("sends only what changed since the last sync", function()
        local summary = { status = "complete", modified = "2026-12-18", rating = 5, note = "Loved it" }
        local states = assert(svc.states:upload({ { hash = HASH, summary = summary } }))
        local body = fake:last("POST").body.books[1]
        assert.are.equal("complete", body.status)
        assert.are.equal(5, body.rating)
        assert.are.equal("Loved it", body.reviewNote)
        assert.are.equal("complete", states[HASH].status)
        local calls = fake:count("POST")
        assert(svc.states:upload({ { hash = HASH, summary = summary } }))
        assert.are.equal(calls, fake:count("POST"))
        summary.rating = nil
        assert(svc.states:upload({ { hash = HASH, summary = summary } }))
        body = fake:last("POST").body.books[1]
        assert.is_true(body.ratingCleared)
        assert.is_nil(body.status)
    end)

    it("normalises KOReader summaries", function()
        local state = States.normalizeSummary({ status = "abandoned", modified = "bad", rating = 7, note = "x" })
        assert.are.equal("abandoned", state.status)
        assert.is_nil(state.status_modified)
        assert.is_nil(state.rating)
        assert.is_nil(States.normalizeSummary({ status = "new" }).status)
    end)

    it("force-pulls the server state with just the hash", function()
        assert.are.same({ hash = HASH }, States.buildPayload(HASH, {}, States.normalizeSummary({}), true))
        assert.is_nil(States.buildPayload(HASH, {}, States.normalizeSummary({}), false))
    end)
end)
