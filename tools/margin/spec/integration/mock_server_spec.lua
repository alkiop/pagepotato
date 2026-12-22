-- luacheck: std +busted
-- The real LuaSocket transport and the whole service against the mock server.
local Build = require("helpers/build")
local MockServer = require("helpers/mock_server")
local Transport = require("apps/margin/bookorbit/transport_luasocket")

describe("Margin BookOrbit service against the mock server", function()
    local server, svc, env, dir

    setup(function() server = MockServer.start() end)
    teardown(function() server.stop() end)

    before_each(function()
        server.control("POST", "reset")
        dir = Build.tempdir()
        svc, env = Build.service({
            transport = Transport.new(), server = server.url, download_dir = dir, store_path = dir .. "/store.json",
        })
    end)
    after_each(function() Build.rmrf(dir) end)

    it("validates both credentials and shows the user's name", function()
        local result = svc.auth:validateAll()
        assert.is_true(result.ok)
        assert.are.equal("Ann Reader", result.key.name)
        assert.are.equal("reader", result.koreader.username)
    end)

    it("types the failure when a credential is wrong", function()
        svc:setCredentials({ api_key = "bok_wrong" })
        local result = svc.auth:validateAll()
        assert.is_false(result.ok)
        assert.are.equal("auth", result.key_error.kind)
        assert.is_not_nil(result.koreader)
        svc:setCredentials({ api_key = "bok_" .. ("r"):rep(49) })
        assert.are.equal("API_KEY_READ_ONLY", svc.auth:validateAll().key_error.code)
        svc:setCredentials({ api_key = "bok_" .. ("n"):rep(49) })
        assert.are.equal("forbidden", svc.auth:validateAll().key_error.kind)
    end)

    it("lists the catalogue, downloads a book and verifies its hash", function()
        local detail = assert(svc.catalog:book(1))
        local seen = {}
        local done = assert(svc.delivery:downloadBook(1, { on_progress = function(n) seen[#seen + 1] = n end }))
        assert.is_false(done.already)
        assert.are.equal(detail.files[1].fileHash, done.hash)
        assert.are.equal(detail.files[1].sizeBytes, done.size)
        assert.are.equal(1, svc.delivery:byHash(done.hash).book_id)
        assert.is_true(assert(svc.delivery:downloadBook(1)).already)
        local thumb = assert(svc.catalog:thumbnail(1, dir .. "/t1.png"))
        assert.is_true(thumb.changed)
        assert.is_false(assert(svc.catalog:thumbnail(1, dir .. "/t1.png")).changed)
    end)

    it("round-trips progress and spots a newer remote position", function()
        local hash = svc.delivery:byBook(1) and svc.delivery:byBook(1).hash
        hash = hash or assert(svc.delivery:downloadBook(1)).hash
        assert.is_false(svc.progress:fetch(hash).has_remote)
        assert(svc.progress:push(hash, 0.4, "/body/DocFragment[3]", env.clock.now() + 100))
        local remote = assert(svc.progress:fetch(hash))
        assert.are.equal(0.4, remote.percentage)
        assert.are.equal("prompt", svc.progress:compare({ has_remote = true, percentage = 0.4, timestamp = env.clock.now() + 100,
            device_id = "other" }, { percentage = 0.1, last_change = 1 }).action)
    end)

    it("queues progress offline and replays it through the outbox", function()
        local hash = assert(svc.delivery:downloadBook(1)).hash
        svc.ctx.network = { isOnline = function() return false end }
        assert.is_true(svc.progress:pushOrQueue(hash, 0.7, "x", env.clock.now()).queued)
        svc.ctx.network = nil
        local report = svc.outbox:drain()
        assert.are.equal(1, report.sent)
        assert.are.equal(0.7, assert(svc.progress:fetch(hash)).percentage)
    end)

    it("runs a full sweep with highlights, sessions and the sweep marker", function()
        local hash = assert(svc.delivery:downloadBook(1)).hash
        local now = env.clock.now()
        svc.ctx.local_books = {
            list = function() return { { hash = hash, title = "Mock Book One" } } end,
            snapshot = function()
                return {
                    annotations = { { datetime = "2026-12-18 11:00:00", drawer = "lighten", pos0 = "/body/p[1]", pos1 = "/body/p[1]", text = "line", page = "1" } },
                    read_events = function(_, _) return { { page = 1, startTime = now - 60, durationSeconds = 30, totalPages = 10 } } end,
                    progress = { percentage = 0.5, progress = "p", timestamp = now },
                }
            end,
        }
        local report = assert(svc.sync:sweep())
        assert.are.equal(1, report.counts.books_matched)
        assert.are.equal(1, report.counts.page_stats)
        assert.are.equal(1, report.counts.annotations)
        local state = server.control("GET", "state")
        assert.are.equal(1, #state.stats)
        assert.are.equal(1, #state.sweeps)
        assert.are.equal(0.5, state.progress[hash].percentage)
    end)

    it("searches, files a request, sees it fulfilled and downloads the book", function()
        local result = assert(svc.requests:search({ title = "Mock Book Two" }))
        assert.are.equal(2, #result.candidates)
        assert.is_true(result.complete)
        assert.are.equal(0, #result.providers)
        server.control("POST", "failing", { providers = { "google" } })
        assert.are.equal("failed", assert(svc.requests:search({ title = "Mock Book Two" })).providers[1].outcome)
        local filed = assert(svc.requests:submit(result.candidates[1]))
        assert.are.equal("pending", filed.request.status)
        assert.are.equal(1, #assert(svc.requests:poll()).items)

        server.control("POST", "requests/" .. filed.request.id, { status = "approved" })
        assert.are.equal("approved", assert(svc.requests:get(filed.request.id)).status)

        server.control("POST", "requests/" .. filed.request.id, { status = "available", matchedBookId = 2 })
        local polled = assert(svc.requests:pollAndDeliver())
        assert.are.equal(1, #polled.downloads)
        assert.is_not_nil(polled.downloads[1].result)
        assert.are.equal(2, svc.delivery:byBook(2).book_id)
        assert.are.equal(0, #assert(svc.requests:poll()).fulfilled)
    end)

    it("gives up on a delivered book that isn't in this reader's library", function()
        assert(svc.requests:poll())
        local id = assert(svc.requests:submit({ provider = "openLibrary", providerId = "OL9", title = "Hidden" })).request.id
        server.control("POST", "requests/" .. id, { status = "available", matchedBookId = 999 })
        assert.are.equal("not_found", assert(svc.requests:pollAndDeliver()).downloads[1].error.kind)
        assert.are.equal(0, #assert(svc.requests:pollAndDeliver()).downloads)
    end)

    it("joins another reader's request, and leaves it without cancelling it for them", function()
        local wanted = { provider = "openLibrary", providerId = "OL1", title = "Shared", authors = { "Ann Author" } }
        local bob = Build.service({ transport = Transport.new(), server = server.url })
        bob:setCredentials({ api_key = "bok_" .. ("b"):rep(49) })
        local id = assert(bob.requests:submit(wanted)).request.id
        assert.is_false(assert(svc.requests:candidateAvailability(wanted)).alreadySubscribed)
        assert.is_true(assert(svc.requests:submit(wanted)).subscribed)
        assert.are.equal(1, #assert(svc.requests:list()).items)

        assert(svc.requests:cancel(id))
        assert.are.equal(0, #assert(svc.requests:list()).items)
        assert.are.equal("pending", assert(bob.requests:get(id)).status)

        server.control("POST", "requests/" .. id, { status = "downloading" })
        assert.are.equal("cancelled", assert(bob.requests:cancel(id)).status)
    end)

    local function as(letter)
        local other = Build.service({ transport = Transport.new(), server = server.url })
        other:setCredentials({ api_key = "bok_" .. letter:rep(49) })
        other.requests:setRights(assert(other.auth:validateKey()))
        return other.requests
    end
    local emma = { provider = "openLibrary", providerId = "OL1", title = "Emma", authors = { "Jane Austen" } }

    it("approves, declines, and finds a request someone else handled", function()
        local item = assert(svc.requests:submit(emma)).request
        local refused = assert(svc.requests:submit({ provider = "openLibrary", providerId = "OL2", title = "Persuasion", authors = { "Jane Austen" } })).request
        local cam = as("p")
        local queue = assert(cam:queue())
        assert.are.equal(2, #queue)
        assert.are.equal("approve", cam:task(queue[1]))
        local libraries, has_default = cam:libraries()
        assert.is_true(has_default)
        assert.are.same({ id = 1, name = "Books" }, libraries[1])
        assert.are.equal("Children", assert(cam:approve(item, 2)).targetLibraryName)
        local _, err = cam:approve(item, 2)
        assert.is_true(cam.moved(err))
        assert(cam:decline(refused, "We have it on paper."))
        assert.truthy(select(2, svc.requests.describe(assert(svc.requests:get(refused.id)))):find("We have it on paper.", 1, true))
        assert.are.equal("choose", cam:task(assert(cam:queue())[1]))

        server.control("POST", "libraries", { names = { "Books" }, default = require("cjson").null })
        libraries, has_default = cam:libraries()
        assert.is_false(has_default)
        assert.are.equal(1, #libraries)
    end)

    it("lists copies, survives a refused one, gets another, and sends back a wrong book", function()
        local item = assert(svc.requests:submit(emma)).request
        local cam = as("p")
        item = assert(cam:approve(item, 1))
        local found = assert(cam:copies(item))
        assert.are.equal(8, #found.releases)
        assert.is_false(found.indexers[2].ok)
        local paid = found.releases[2]
        local _, err = cam:choose(item, paid)
        assert.are.equal("GRAB_VIP_REQUIRED", err.code)
        item = assert(cam:queue())[1]
        found = assert(cam:copies(item))
        assert.is_true(found.releases[2].tried)
        assert.is_nil(found.releases[1].tried)

        -- Another title is another list; copies from the first are gone.
        local first = found.releases[1]
        assert.truthy(assert(cam:copies(item, "The Watsons")).releases[1].title:find("The Watsons", 1, true))
        _, err = cam:choose(item, first)
        assert.are.equal("GRAB_RELEASE_REFUSED", err.code)
        found = assert(cam:copies(item))
        item = assert(cam:choose(item, found.releases[1]))
        assert.are.equal("grabbed", item.status)
        assert.are.equal(0, #assert(cam:queue()))
        _, err = cam:choose(item, found.releases[1])
        assert.is_true(cam.moved(err))

        server.control("POST", "requests/" .. item.id, { status = "needs_review" })
        assert.are.equal("mismatch", assert(cam:review(item)).verification.rows[1].verdict)
        assert.are.equal("choose", cam:task(assert(cam:discard(item))))
        server.control("POST", "requests/" .. item.id, { status = "needs_review" })
        assert.are.equal("available", assert(cam:keep(item)).status)
    end)

    it("files a request to choose a copy for, only with that right and at most ten", function()
        local dee = as("s")
        local item = assert(dee:submit(emma, { choose_for = 1 })).request
        assert.are.equal("approved", item.status)
        assert.are.equal("choose", dee:task(item))
        assert.are.equal("grabbed", assert(dee:choose(item, assert(dee:copies(item)).releases[1])).status)
        for i = 2, 10 do assert(dee:submit({ provider = "openLibrary", providerId = "OLX" .. i, title = "Book " .. i, authors = { "A" } }, { choose_for = 1 })) end
        local _, err = dee:submit({ provider = "openLibrary", providerId = "OLX11", title = "Book 11", authors = { "A" } }, { choose_for = 1 })
        assert.are.equal("SUBMIT_SELF_SERVE_LIMIT", err.code)
        assert.is_true(dee:rights().choose)

        server.control("POST", "permissions", { user = 4, permissions = { "book_request_access" } })
        _, err = dee:submit({ provider = "openLibrary", providerId = "OLX12", title = "Book 12", authors = { "A" } }, { choose_for = 1, queue_if_offline = false })
        assert.are.equal("RIGHT_WITHDRAWN", err.code)
        assert.is_false(dee:rights().choose)
        assert.is_nil(dee:task(item))
    end)

    it("never sends both credentials on one request", function()
        assert(svc.capabilities:fetch())
        local headers = server.control("GET", "state").last_headers
        assert.is_nil(headers["authorization"])
        assert.are.equal("reader", headers["x-auth-user"])
    end)
end)
