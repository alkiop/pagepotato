-- luacheck: std +busted
local Build = require("helpers/build")
local Coordinator = require("apps/margin/bookorbit/coordinator")
local Errors = require("apps/margin/bookorbit/errors")
local FakeTransport = require("helpers/fake_transport")
local Outbox = require("apps/margin/bookorbit/outbox")
local Store = require("apps/margin/bookorbit/store")

describe("Margin BookOrbit outbox", function()
    local svc, env, outcomes, calls

    before_each(function()
        local fake = FakeTransport.new()
        svc, env = Build.service({ transport = fake })
        outcomes, calls = {}, {}
        svc.outbox:register("test", function(payload)
            table.insert(calls, payload.n)
            local outcome = table.remove(outcomes, 1) or true
            if type(outcome) == "table" then return nil, outcome end
            return outcome
        end)
    end)

    it("coalesces by key and replays in order", function()
        svc.outbox:enqueue("test", "a", { n = 1 })
        svc.outbox:enqueue("test", "b", { n = 2 })
        svc.outbox:enqueue("test", "a", { n = 3 })
        local report = svc.outbox:drain()
        assert.are.same({ 2, 3 }, calls)
        assert.are.equal(2, report.sent)
        assert.are.equal(0, report.remaining)
    end)

    it("never drops entries, nor a change queued during its own replay", function()
        for i = 1, 1001 do svc.outbox:enqueue("test", "k" .. i, { n = i }) end
        assert.are.equal(1001, (svc.outbox:count()))
        svc.outbox:register("late", function(payload)
            if payload.n == 1 then svc.outbox:enqueue("late", "x", { n = 2 }) end
            return true
        end)
        svc.outbox:enqueue("late", "x", { n = 1 })
        svc.outbox:drain()
        assert.are.equal(2, svc.outbox:get("x").payload.n)
    end)

    it("backs off transient failures, then blocks after the maximum attempts", function()
        svc.outbox:enqueue("test", "a", { n = 1 })
        for _ = 1, Outbox.MAX_ATTEMPTS do table.insert(outcomes, Errors.new("network")) end
        svc.outbox:drain()
        assert.are.equal(1, #calls)
        svc.outbox:drain() -- still backing off
        assert.are.equal(1, #calls)
        for attempt = 2, Outbox.MAX_ATTEMPTS do
            env.clock.advance(Outbox.RETRY_MAX_DELAY + 1)
            svc.outbox:drain()
            assert.are.equal(attempt, #calls)
        end
        local _, blocked = svc.outbox:count()
        assert.are.equal(1, blocked)
        env.clock.advance(Outbox.RETRY_MAX_DELAY + 1)
        svc.outbox:drain()
        assert.are.equal(Outbox.MAX_ATTEMPTS, #calls) -- automatic drains skip blocked entries
        local report = svc.outbox:drain({ manual = true })
        assert.are.equal(1, report.sent)
    end)

    it("blocks permanent failures at once and honours Retry-After", function()
        svc.outbox:enqueue("test", "a", { n = 1 })
        svc.outbox:enqueue("test", "b", { n = 2 })
        outcomes = { Errors.new("invalid_request", { status = 400 }), Errors.new("rate_limited", { retry_after = 7200 }) }
        local report = svc.outbox:drain()
        assert.are.equal(1, report.blocked)
        assert.are.equal(1, report.failed)
        assert.are.equal(env.clock.t + 7200, svc.outbox:get("b").next_at)
        assert.are.equal("invalid_request", svc.outbox:get("a").error.kind) -- what the Store tells the reader
    end)

    it("stops the drain on an auth error", function()
        svc.outbox:enqueue("test", "a", { n = 1 })
        svc.outbox:enqueue("test", "b", { n = 2 })
        outcomes = { Errors.new("auth", { status = 401 }) }
        local report = svc.outbox:drain()
        assert.are.same({ 1 }, calls)
        assert.are.equal("auth", report.stopped_by.kind)
        assert.are.equal(2, report.remaining)
    end)

    it("survives a restart (persisted in the store file)", function()
        local dir = Build.tempdir()
        local path = dir .. "/state.json"
        local fake = FakeTransport.new()
        local first = Build.service({ transport = fake, store_path = path })
        first.outbox:enqueue("progress", "progress:x", { hash = "x", percentage = 0.5, timestamp = 1 })
        local store = Store.new({ fs = env.fs, json = env.json, path = path })
        local second = Build.service({ transport = fake, store = store })
        assert.are.equal(0.5, second.outbox:get("progress:x").payload.percentage)
        assert.are.equal(first:device().id, second:device().id)
        assert.is_nil(env.fs:read(path):find(Build.API_KEY, 1, true))
        Build.rmrf(dir)
    end)
end)

describe("Margin BookOrbit coordinator", function()
    it("serialises jobs, coalesces by family and runs by priority", function()
        local order = {}
        local coordinator = Coordinator.new({ now = function() return 0 end })
        local release
        coordinator:submit({ family = "sweep", async = true, run = function(done) release = done order[#order + 1] = "sweep" end })
        assert.are.equal("queued", (coordinator:submit({ family = "auto", run = function() order[#order + 1] = "auto1" end })))
        coordinator:submit({ family = "auto", run = function() order[#order + 1] = "auto2" end })
        coordinator:submit({ family = "open", priority = Coordinator.PRIORITY.lifecycle, run = function() order[#order + 1] = "open" end })
        assert.are.equal("kept", (coordinator:submit({ family = "open", priority = Coordinator.PRIORITY.auto, run = function() end })))
        assert.are.equal(2, coordinator:queuedCount())
        release()
        assert.are.same({ "sweep", "open", "auto2" }, order)
        assert.is_false(coordinator:isBusy())
    end)

    it("keeps going after a job error", function()
        local errors, ran = {}, false
        local coordinator = Coordinator.new()
        coordinator:submit({ family = "a", run = function() error("boom") end, on_error = function(e) table.insert(errors, e) end })
        coordinator:submit({ family = "b", run = function() ran = true end })
        assert.are.equal(1, #errors)
        assert.is_true(ran)
    end)
end)

describe("Margin BookOrbit sync", function()
    local fake, svc, online
    local H1, H2 = string.rep("a1", 16), string.rep("b2", 16)

    before_each(function()
        fake = FakeTransport.new()
        Build.withCapabilities(fake)
        online = true
        fake:on("POST", "/api/v1/koreader/plugin/match%-check", function(req)
            local matches = {}
            for _, hash in ipairs(req.body.hashes) do
                if hash == H1 then table.insert(matches, { hash = hash, bookId = 1, bookFileId = 11 }) end
            end
            return { status = 200, body = { matches = matches, libraryVersion = "lv1" } }
        end)
        fake:on("POST", "/api/v1/koreader/plugin/page%-stats", function(req)
            return { status = 200, body = { results = { { hash = req.body.books[1].hash, watermark = 5 } }, unmatched = {} } }
        end)
        fake:on("POST", "/api/v1/koreader/plugin/annotations/exchange", function(req)
            return { status = 200, body = { results = { { hash = req.body.books[1].hash, toApply = { add = {}, edit = {}, delete = {} } } } } }
        end)
        fake:on("POST", "/api/v1/koreader/plugin/book%-states", function(req)
            return { status = 200, body = { results = { { hash = req.body.books[1].hash, statusSet = true, status = "reading" } }, unmatched = {} } }
        end)
        fake:on("POST", "/api/v1/koreader/plugin/progress", function(req)
            return { status = 200, body = { results = { { hash = req.body.items[1].hash, accepted = true } }, unmatched = {} } }
        end)
        fake:on("PUT", "/api/v1/koreader/syncs/progress", function() return { status = 200, body = {} } end)
        fake:on("GET", "/api/v1/koreader/syncs/progress/(%x+)", function() return { status = 200, body = {} } end)
        fake:on("POST", "/api/v1/koreader/plugin/sweeps", function() return { status = 200, body = { ok = true } } end)
        fake:on("GET", "/api/v1/book%-requests", function() return { status = 200, body = { items = {}, total = 0 } } end)
        local local_books = {
            list = function() return { { hash = H1, title = "One" }, { hash = H2, title = "Two" } } end,
            snapshot = function(hash)
                return {
                    annotations = { { datetime = "2026-12-01 10:00:00", drawer = "lighten", text = "t", pos0 = "/p" } },
                    summary = { status = "reading" },
                    read_events = function(watermark) if watermark == 0 then return { { page = 1, startTime = 5, durationSeconds = 9, totalPages = 9 } } end return {} end,
                    progress = { percentage = 0.25, progress = "/p", timestamp = 100 },
                    hash = hash,
                }
            end,
        }
        svc = Build.service({ transport = fake, local_books = local_books, network = { isOnline = function() return online end } })
    end)

    it("runs a full sweep in the plugin's order", function()
        local report = assert(svc.sync:sweep({ manual = true }))
        assert.are.same({ H2 }, report.unmatched)
        assert.are.equal(1, report.counts.books_matched)
        assert.are.equal(1, report.counts.page_stats)
        assert.are.equal(1, report.counts.annotations)
        local order = {}
        for _, req in ipairs(fake.requests) do
            local name = req.path:match("/plugin/([%w%-]+)") or req.path:match("/api/v1/([%w%-]+)")
            if order[#order] ~= name then table.insert(order, name) end
        end
        assert.are.same({ "version", "match-check", "page-stats", "annotations", "book-states", "progress", "catalog", "auth", "book-requests", "user-preferences", "sweeps" }, order)
        assert.are.equal(1, fake:last("POST", "/api/v1/koreader/plugin/sweeps").body.booksMatched)
        assert.are.equal(11, fake:last("POST", "/api/v1/koreader/plugin/page%-stats").body.books[1].bookFileId)
        -- The same positions are not pushed twice.
        local pushes = fake:count("POST", "/api/v1/koreader/plugin/progress")
        assert(svc.sync:sweep())
        assert.are.equal(pushes, fake:count("POST", "/api/v1/koreader/plugin/progress"))
    end)

    it("reads what the account may do again at every sweep, and keeps it when that fails", function()
        local answer = { status = 200, body = { id = 1, name = "Ann", permissions = { "book_request_access", "manage_book_requests" } } }
        fake:on("GET", "/api/v1/auth/me", function() return answer end)
        assert(svc.sync:sweep())
        assert.is_true(svc.requests:rights().approve)
        answer = { status = 502, body = {} }
        assert(svc.sync:sweep())
        assert.is_true(svc.requests:rights().approve)
        answer = { status = 200, body = { id = 1, name = "Ann", permissions = { "book_request_access" } } }
        assert(svc.sync:sweep())
        assert.is_false(svc.requests:rights().approve)
    end)

    it("keeps a book marked for the next sweep when its page stats fail", function()
        fake:replace("POST", "/api/v1/koreader/plugin/page%-stats", function() return { status = 500, body = {} } end)
        local report = assert(svc.sync:sweep())
        assert.are.equal("stats", report.errors[1].phase)
        assert.is_true(svc.sync:bookState(H1).needs_sync)
    end)

    it("queues the position and defers the rest when a book closes offline", function()
        online = false
        local report = svc.sync:onBookClose({ hash = H1, percentage = 0.5, progress = "/q", timestamp = 200,
            annotations = {}, summary = {} })
        assert.is_true(report.offline)
        assert.is_true(report.progress.queued)
        assert.is_true(svc.sync:bookState(H1).needs_sync)
        assert.are.equal(0, fake:count("PUT"))
        online = true
        local sweep = assert(svc.sync:sweep())
        assert.are.equal(1, sweep.outbox.sent)
        assert.is_nil(svc.sync:bookState(H1).needs_sync)
    end)

    it("syncs a closed book right away when online", function()
        local report = svc.sync:onBookClose({ hash = H1, percentage = 0.5, progress = "/q", timestamp = 200,
            annotations = {}, summary = { status = "reading" },
            read_events = function() return {} end })
        assert.is_true(report.progress.sent)
        assert.truthy(report.book.annotations)
        assert.truthy(report.book.states)
        -- Nothing newer than the pushed position: the sweep does not send it again.
        assert(svc.sync:sweep())
        assert.are.equal(0, fake:count("POST", "/api/v1/koreader/plugin/progress"))
    end)

    it("refuses to sweep offline or on a server that is too old", function()
        online = false
        local _, err = svc.sync:sweep()
        assert.are.equal("network", err.kind)
        online = true
        fake:replace("GET", "/api/v1/koreader/plugin/version", function()
            return { status = 200, body = { capabilities = {} } }
        end)
        svc.capabilities:reset()
        _, err = svc.sync:sweep()
        assert.are.equal("unsupported", err.kind)
    end)

    it("runs syncs through the coordinator with lifecycle priority", function()
        local ran
        local outcome, job = svc:schedule("open", "book", function(service) ran = service end)
        assert.are.equal("started", outcome)
        assert.are.equal(Coordinator.PRIORITY.lifecycle, job.priority)
        assert.are.equal(svc, ran)
        local status = svc:status()
        assert.is_true(status.has_key)
        assert.is_false(status.secrets_persistent)
        assert.are.equal("memory", status.secret_store)
    end)
end)
