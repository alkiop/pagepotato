-- luacheck: std +busted
local Build = require("helpers/build")
local Errors = require("apps/margin/bookorbit/errors")
local FakeTransport = require("helpers/fake_transport")
local Requests = require("apps/margin/bookorbit/requests")

local function sse(events)
    local parts = {}
    for index, event in ipairs(events) do
        if event.event then table.insert(parts, "event: " .. event.event .. "\n") end
        table.insert(parts, "id: " .. index .. "\ndata: " .. event.data .. "\n\n")
    end
    return table.concat(parts)
end

describe("Margin BookOrbit requests", function()
    local fake, svc, items

    before_each(function()
        fake = FakeTransport.new()
        Build.withCapabilities(fake)
        items = {}
        fake:on("GET", "/api/v1/metadata%-fetch/providers", function()
            return { status = 200, body = { { key = "openlibrary", label = "Open Library" }, { key = "google", label = "Google Books" } } }
        end)
        fake:on("GET", "/api/v1/book%-requests", function(req)
            return { status = 200, body = { items = items, total = #items, query = req.query } }
        end)
        svc = Build.service({ transport = fake })
    end)

    it("has a word and a sentence for every status, and keeps server text out of them", function()
        for status, word in pairs({
            pending = "Waiting", approved = "Approved", searching = "On its way", grabbed = "On its way", downloading = "On its way",
            importing = "On its way", needs_review = "Being checked", available = "Ready", rejected = "Declined",
            failed = "Couldn't get it", cancelled = "Cancelled", something_new = "Approved",
        }) do
            local got, sentence = Requests.describe({ status = status, title = "100% Dune", statusReason = "/srv/books" })
            assert.are.equal(word, got)
            assert.truthy(sentence:find("100% Dune", 1, true))
            assert.is_nil(sentence:find("/srv", 1, true))
        end
        local function sentence(item) return (select(2, Requests.describe(item, "Emma by Jane Austen"))) end
        assert.are.equal("Emma by Jane Austen was declined.\n\nToo long.", sentence({ status = "rejected", decisionNote = "Too long." }))
        assert.are.equal("BookOrbit couldn't get Emma by Jane Austen. Nothing suitable was found yet.",
            sentence({ status = "failed", failureCode = "ALL_TRIED" }))
        assert.truthy(sentence({ status = "approved", failureCode = "AUTOMATION_DISABLED" }):find("by hand", 1, true))
    end)

    it("knows which book a request delivered", function()
        assert.are.equal(12, Requests.fulfilledBookId({ status = "available", matchedBookId = 12, targetBookId = 3 }))
        assert.are.equal(3, Requests.fulfilledBookId({ status = "available", targetBookId = 3 }))
        assert.is_nil(Requests.fulfilledBookId({ status = "approved", matchedBookId = 12 }))
    end)

    it("streams metadata search results over SSE with the API key", function()
        local body = sse({
            { data = '{"provider":"openlibrary","providerId":"OL1","title":"Dune","authors":["Frank Herbert"]}' },
            { event = "provider-status", data = '{"provider":"google","outcome":"timeout"}' },
            { data = '{"provider":"openlibrary","providerId":"OL1","title":"Dune"}' },
            { data = '{"provider":"google","providerId":"g1","title":"Dune Messiah"}' },
        })
        local chunks = {}
        for index = 1, #body, 7 do table.insert(chunks, body:sub(index, index + 6)) end
        fake:on("GET", "/api/v1/metadata%-fetch/stream", function()
            return { status = 200, headers = { ["content-type"] = "text/event-stream" }, chunks = chunks }
        end)
        local seen = {}
        local result = assert(svc.requests:search({ title = "Dune" }, { on_candidate = function(c) table.insert(seen, c.title) end }))
        assert.is_true(result.complete)
        assert.are.equal(2, #result.candidates)
        assert.are.same({ "Dune", "Dune Messiah" }, seen)
        assert.are.equal("timeout", result.providers[1].outcome)
        local req = fake:last("GET", "/api/v1/metadata%-fetch/stream")
        assert.are.equal("Dune", req.query.title)
        assert.are.equal("ebook", req.query.mediaKind)
        assert.are.equal("20", req.query.resultsPerProvider)
        assert.are.equal("text/event-stream", req.headers.accept)
        assert.truthy(req.headers.authorization)
    end)

    it("lets the caller stop a search early and keeps partial results on a timeout", function()
        fake:on("GET", "/api/v1/metadata%-fetch/stream", function()
            return { status = 200, chunks = { sse({ { data = '{"provider":"a","providerId":"1","title":"A"}' },
                { data = '{"provider":"a","providerId":"2","title":"B"}' } }) } }
        end)
        local result = assert(svc.requests:search({ author = "X" }, { on_candidate = function() return false end }))
        assert.is_true(result.stopped)
        assert.are.equal(1, #result.candidates)

        fake:replace("GET", "/api/v1/metadata%-fetch/stream", function()
            return { status = 200, chunks = { sse({ { data = '{"provider":"a","providerId":"1","title":"A"}' } }) }, cut = "closed" }
        end)
        local _, err = svc.requests:search({ title = "A" })
        assert.are.equal("network", err.kind)

        fake:replace("GET", "/api/v1/metadata%-fetch/stream", function()
            return { status = 200, chunks = { sse({ { data = '{"provider":"a","providerId":"1","title":"A"}' } }) }, cut = "timeout" }
        end)
        result = assert(svc.requests:search({ title = "A" }))
        assert.is_true(result.timed_out)
        assert.are.equal(1, #result.candidates)
        assert.is_nil(svc.requests:search({ title = "  " }))
    end)

    it("checks availability and builds the request like the web form", function()
        fake:on("POST", "/api/v1/book%-requests/availability", function(req)
            return { status = 200, body = { { ownedBookId = req.body.items[1].isbn13 == "9780441013593" and 77 or nil,
                existingRequestId = nil, alreadySubscribed = false } } }
        end)
        local candidate = { provider = "openlibrary", providerId = "OL1", title = "Dune", authors = { "Frank Herbert" },
            isbn13 = "9780441013593", coverUrl = "https://covers.example/1.jpg", seriesIndex = 1.5, publishedYear = 1965 }
        local found = assert(svc.requests:candidateAvailability(candidate))
        assert.are.equal(77, found.ownedBookId)
        assert.are.equal("ebook", fake:last("POST").body.items[1].mediaKind)

        local body = Requests.buildSubmission(candidate, {
            provider_labels = { openlibrary = "Open Library" },
            others = { candidate, { provider = "google", providerId = "g1", isbn13 = "9780441013593" } },
        })
        assert.are.equal("ebook", body.mediaKind)
        assert.are.equal(2, #body.metadataSources)
        assert.are.equal("Open Library", body.metadataSources[1].providerLabel)
        assert.are.equal("google", body.metadataSources[2].providerLabel)
        assert.is_nil(body.seriesIndex) -- the server wants an integer
        assert.is_nil(body.selfServe)
        assert.is_nil(body.userId)
        assert.are.same({ "epub" }, body.preferredFormats)
    end)

    it("asks for the edition the reader can read", function()
        local fr = { provider = "a", providerId = "1", title = "Dune", authors = { "Frank Herbert" }, language = "French",
            isbn13 = "fr", coverUrl = "https://x/1.jpg", publishedYear = 1970, seriesIndex = "1" }
        local bare = { provider = "b", providerId = "2", title = "Dune", authors = { "Frank Herbert" } }
        local en = { provider = "c", providerId = "3", title = "DUNE", authors = { "Frank Herbert" }, language = "eng",
            isbn13 = "en", seriesIndex = "2" }
        local groups = Requests.group({ bare, fr, en })
        assert.are.equal(1, #groups)
        assert.are.equal(fr, groups[1].candidate)

        local body = Requests.buildSubmission(fr, { others = { bare, en }, language = "en" })
        assert.are.equal("en", body.isbn13)
        assert.are.equal("en", body.language)
        assert.are.equal(2, body.seriesIndex)
        assert.are.equal(2, #body.metadataSources) -- not the French one: its ISBN would find a French file

        body = Requests.buildSubmission({ provider = "a", providerId = "1", title = ("é"):rep(300), seriesIndex = "1.5",
            subtitle = ("x"):rep(501), coverUrl = "/local.jpg" }, {})
        assert.are.equal(("é"):rep(249), body.title)
        assert.is_nil(body.seriesIndex or body.subtitle or body.coverUrl)
    end)

    it("only offers a choice of language when there is one", function()
        local function records(...)
            local list = {}
            for i, language in ipairs({ ... }) do list[i] = { language = language ~= "" and language or nil } end
            return list
        end
        local requests = svc.requests
        assert.are.same({ "en" }, requests:languageChoices(records("fr", "fr")))
        fake:on("GET", "/api/v1/user%-preferences/book%-requests", function()
            return { status = 200, body = { settings = { defaultLanguage = "de" } } }
        end)
        assert(requests:poll())
        assert.are.same({ "de" }, requests:languages())

        requests:setLanguages({ "en", "fr", "de", "it" })
        assert.are.same({ "fr" }, requests:languageChoices(records("fr-FR", "Spanish", "")))
        assert.are.same({ "fr", "en" }, requests:languageChoices(records("en", "French", "fre")))
        assert.are.same({ "en", "fr", "de" }, requests:languageChoices(records("", "es")))
    end)

    it("finds a book the library has under any of its records", function()
        local groups = {
            { candidate = { provider = "a", providerId = "1", title = "A" }, others = { { provider = "b", providerId = "2", title = "A" } } },
            { candidate = { provider = "a", providerId = "3", title = "B" }, others = {} },
        }
        assert.is_false(svc.requests:checkGroups(groups)) -- no answer
        assert.is_nil(groups[1].owned)
        fake:on("POST", "/api/v1/book%-requests/availability", function(req)
            local answer = {}
            for i, item in ipairs(req.body.items) do
                answer[i] = { ownedBookId = item.providerId == "2" and 7 or nil, existingRequestId = item.providerId == "3" and 9 or nil,
                    alreadySubscribed = false }
            end
            return { status = 200, body = answer }
        end)
        assert.is_true(svc.requests:checkGroups(groups))
        assert.are.equal(7, groups[1].owned)
        assert.are.equal(9, groups[2].asked)
        assert.is_false(groups[2].requested)
    end)

    it("submits a request and remembers it", function()
        fake:on("POST", "/api/v1/book%-requests", function(req)
            return { status = 201, body = { request = { id = 5, title = req.body.title, status = "pending", updatedAt = "t1" }, subscribed = false } }
        end)
        local result = assert(svc.requests:submit({ provider = "openlibrary", providerId = "OL1", title = "Dune" }, { note = "please" }))
        assert.are.equal("pending", result.request.status)
        assert.are.equal("please", fake:last("POST", "/api/v1/book%-requests").body.note)
        assert.are.equal("Open Library", fake:last("POST", "/api/v1/book%-requests").body.metadataSources[1].providerLabel)
        assert.are.equal("en", fake:last("POST", "/api/v1/book%-requests").body.language)
        assert.are.equal("pending", svc.requests:known()["5"].status)
    end)

    it("queues a request while offline and replays it once, idempotently", function()
        local created = 0
        fake:on("POST", "/api/v1/book%-requests", function()
            created = created + 1
            return { status = 201, body = { request = { id = 6, title = "Dune", status = "pending" }, subscribed = false } }
        end)
        local exists = false
        fake:on("POST", "/api/v1/book%-requests/availability", function()
            return { status = 200, body = { { existingRequestId = exists and 6 or nil, alreadySubscribed = exists } } }
        end)
        local candidate = { provider = "openlibrary", providerId = "OL1", title = "Dune" }
        fake:setOffline(true)
        local queued = assert(svc.requests:submit(candidate, { queue_if_offline = true, provider_labels = {} }))
        assert.is_true(queued.queued)
        fake:setOffline(false)
        local report = svc.outbox:drain()
        assert.are.equal(1, report.sent)
        assert.are.equal(1, created)

        -- Queued again, but the request now exists: dropped, not duplicated.
        fake:setOffline(true)
        svc.requests:submit(candidate, { queue_if_offline = true, provider_labels = {} })
        fake:setOffline(false)
        exists = true
        report = svc.outbox:drain()
        assert.are.equal(1, report.dropped)
        assert.are.equal(1, created)
    end)

    it("lists, gets, cancels, and dismisses requests", function()
        items = { { id = 1, status = "searching" } }
        fake:on("GET", "/api/v1/book%-requests/(%d+)", function(_, id) return { status = 200, body = { id = tonumber(id), status = "rejected", decisionNote = "no" } } end)
        fake:on("GET", "/api/v1/book%-requests/summary", function() return { status = 200, body = { pending = 1, active = 2 } } end)
        fake:on("POST", "/api/v1/book%-requests/(%d+)/cancel", function(req, id) return { status = 200, body = { id = tonumber(id), status = "cancelled", echo = req.body } } end)
        fake:on("POST", "/api/v1/book%-requests/(%d+)/dismiss", function() return { status = 200, body = { ok = true } } end)
        local page = assert(svc.requests:list())
        assert.are.equal("searching", page.items[1].status)
        assert.are.equal("createdAt", page.query.sortBy)
        assert.are.equal("rejected", svc.requests:get(3).status)
        assert.are.equal(2, svc.requests:summary().active)
        local cancelled = assert(svc.requests:cancel(3))
        assert.is_false(cancelled.echo.deleteFiles)
        assert(svc.requests:dismiss(3))
    end)

    it("detects newly fulfilled requests, but not ones fulfilled before setup", function()
        items = {
            { id = 1, status = "available", matchedBookId = 10, updatedAt = "a" },
            { id = 2, status = "approved", updatedAt = "a" },
        }
        local first = assert(svc.requests:poll())
        assert.are.equal(0, #first.fulfilled)
        assert.are.equal(2, #first.changed)

        items[2] = { id = 2, status = "available", matchedBookId = 20, updatedAt = "b" }
        local second = assert(svc.requests:poll())
        assert.are.equal(1, #second.fulfilled)
        assert.are.equal(20, second.fulfilled[1].fulfilled_book_id)
        assert.are.equal(1, #second.changed)

        svc.requests:markHandled(2)
        assert.are.equal(0, #assert(svc.requests:poll()).fulfilled)
    end)

    it("downloads fulfilled books through delivery and marks them handled", function()
        items = {}
        assert(svc.requests:poll())
        items = { { id = 3, status = "available", matchedBookId = 30, updatedAt = "c" } }
        local downloaded = {}
        svc.ctx.delivery.downloadBook = function(_, book_id)
            table.insert(downloaded, book_id)
            return { path = "/x", book_id = book_id }
        end
        local result = assert(svc.requests:pollAndDeliver())
        assert.are.same({ 30 }, downloaded)
        assert.truthy(result.downloads[1].result)
        assert.is_true(svc.requests:known()["3"].handled)
    end)

    it("stops asking for a delivered book this account can't see, but not after a dropped connection", function()
        assert(svc.requests:poll())
        items = { { id = 3, status = "available", matchedBookId = 30 }, { id = 4, status = "available", matchedBookId = 40 } }
        local asked = {}
        svc.ctx.delivery.downloadBook = function(_, book_id)
            table.insert(asked, book_id)
            return nil, Errors.new(book_id == 30 and "not_found" or "timeout")
        end
        assert(svc.requests:pollAndDeliver())
        assert(svc.requests:pollAndDeliver())
        assert.are.same({ 30, 40, 40 }, asked)
        assert.are.equal("missing", svc.requests:known()["3"].handled)
    end)

    it("knows what the account may do besides asking", function()
        local user = { id = 7, name = "Ann", permissions = {} }
        fake:on("GET", "/api/v1/auth/me", function() return { status = 200, body = user } end)
        local function rights(permissions, superuser)
            user.permissions, user.isSuperuser = permissions, superuser
            return assert(svc.auth:validateKey()).rights
        end
        assert.are.same({ approve = false, choose = false }, rights({ "book_request_access" }))
        assert.are.same({ approve = true, choose = false }, rights({ "book_request_access", "manage_book_requests" }))
        assert.are.same({ approve = false, choose = true }, rights({ "book_request_access", "book_request_self_fulfill" }))
        assert.are.same({ approve = false, choose = false }, rights({ "manage_book_requests" }))
        assert.are.same({ approve = true, choose = true }, rights({}, true))

        assert.are.same({}, svc.requests:rights())
        svc.requests:setRights(svc.auth:validateKey())
        assert.are.same({ approve = true, choose = true, me = 7 }, svc.requests:rights())
    end)

    it("says what a request waits for, and only to those who may do it", function()
        local function task(rights, item)
            svc.requests:setRights({ id = 7, rights = rights })
            return svc.requests:task(item)
        end
        local approver, chooser, reader = { approve = true }, { choose = true }, {}
        for status, tasks in pairs({
            pending = { "approve", nil }, approved = { "choose", "choose" }, failed = { "choose", "choose" },
            needs_review = { "review", "review" }, downloading = {}, available = {}, rejected = {},
        }) do
            local item = { status = status, userId = 7 }
            assert.are.equal(tasks[1], task(approver, item))
            assert.are.equal(tasks[2], task(chooser, item))
            assert.is_nil(task(reader, item))
        end
        assert.is_nil(task(chooser, { status = "approved", userId = 8 }))
        assert.are.equal("choose", task(chooser, { status = "approved", userId = 8, fulfillerUserId = 7 }))
        assert.is_nil(task(chooser, { status = "approved", userId = 7, fulfillerUserId = 8 }))
    end)

    it("says how much of a book on its way has arrived", function()
        local function sentence(status, percent)
            return (select(2, Requests.describe({ status = status, title = "Emma", download = { progressPercent = percent } })))
        end
        assert.truthy(sentence("downloading", 42.6):find("42% of it has arrived.", 1, true))
        assert.is_nil(sentence("grabbed", 0):find("arrived", 1, true))
        assert.is_nil(sentence("approved", 42):find("42", 1, true))
    end)

    it("describes a copy by format, size and at most one warning", function()
        local function copy(change)
            local out = { title = "Emma", formats = { "epub" }, sizeBytes = 600000, language = "en", seeders = 40,
                reasons = { { code = "authorMatch", points = 61 }, { code = "expectedSize", points = 10 } } }
            for key, value in pairs(change) do out[key] = value end
            return out
        end
        local function facts(change) return (Requests.describeCopy(copy(change))) end
        assert.are.equal("EPUB · 600 KB", facts({}))
        assert.are.equal("EPUB, MOBI, AZW3 +1 · 1.5 MB", facts({ formats = { "epub", "mobi", "azw3", "pdf" }, sizeBytes = 1500000 }))
        local bare = copy({ formats = {}, sizeBytes = 0 })
        bare.sizeBytes, bare.language, bare.seeders = nil, nil, nil
        assert.are.equal("Format not stated · Language not stated", (Requests.describeCopy(bare)))
        assert.are.equal("Format not stated · 38 MB", facts({ formats = {}, sizeBytes = 38000000 }))
        assert.are.equal("EPUB", facts({ sizeBytes = 0 }))
        -- In this order: each case also has every later warning.
        local reasons = { { code = "titleMatch", points = 18 }, { code = "suspiciousSize", points = -25 }, { code = "likelySeveralBooks", points = -5 } }
        local worst = copy({ tried = true, vipOnly = true, reasons = reasons, abridged = true, seeders = 3, language = "", fileCount = 31 })
        local function warning() return (Requests.describeCopy(worst)):match("600 KB · (.*)") end
        assert.are.equal("Already tried", warning())
        worst.tried = nil
        assert.are.equal("Needs a paid account", warning())
        worst.vipOnly = false
        assert.are.equal("Probably another book", warning())
        reasons[1].points = 61
        assert.are.equal("Unlikely size", warning())
        table.remove(reasons, 2)
        assert.are.equal("May be several books", warning())
        table.remove(reasons, 2)
        assert.are.equal("Abridged", warning())
        worst.abridged = nil
        assert.are.equal("Few people share it", warning())
        worst.seeders = nil
        assert.are.equal("Language not stated", warning())

        assert.are.equal("The title and author match. The format is EPUB. 600\u{00A0}KB is a normal size for a book. It's in English. 40\u{00A0}people share it.",
            (select(2, Requests.describeCopy(copy({})))))
        assert.truthy(select(2, Requests.describeCopy(copy({ seeders = 1 }))):find("1\u{00A0}person shares it.", 1, true))
    end)

    it("notices a right that was withdrawn, and only that", function()
        svc.requests:setRights({ id = 7, rights = { approve = true, choose = false } })
        local permissions = { "book_request_access", "manage_book_requests" }
        fake:on("GET", "/api/v1/auth/me", function() return { status = 200, body = { id = 7, name = "Ann", permissions = permissions } } end)
        fake:on("POST", "/api/v1/admin/book%-requests/(%d+)/approve", function()
            return { status = 403, body = { message = "No access to this library" } }
        end)
        local _, err = svc.requests:approve({ id = 3 }, 9)
        assert.are.equal("forbidden", err.kind)
        assert.is_nil(err.code)
        assert.is_true(svc.requests:rights().approve)
        permissions = { "book_request_access" }
        _, err = svc.requests:approve({ id = 3 }, 9)
        assert.are.equal("RIGHT_WITHDRAWN", err.code)
        assert.is_false(svc.requests:rights().approve)
    end)

    it("stays off the approver's and release routes unless asked", function()
        items = { { id = 1, status = "available", matchedBookId = 1 } }
        svc.ctx.delivery.downloadBook = function() return { path = "/x" } end
        fake:on("POST", "/api/v1/book%-requests", function() return { status = 201, body = { request = { id = 9 } } } end)
        fake:on("POST", "/api/v1/book%-requests/availability", function() return { status = 200, body = { {} } } end)
        fake:on("GET", "/api/v1/metadata%-fetch/stream", function() return { status = 200, chunks = {} } end)
        svc.requests:search({ title = "x" })
        svc.requests:submit({ provider = "a", providerId = "1", title = "x" })
        svc.requests:poll()
        svc.requests:pollAndDeliver()
        for _, req in ipairs(fake.requests) do
            assert.is_nil(req.path:find("/admin/", 1, true))
            assert.is_nil(req.path:find("fulfil", 1, true))
            assert.is_nil(req.path:find("release", 1, true))
            assert.is_nil(req.path:find("indexer", 1, true))
            assert.is_nil(req.path:find("grab", 1, true))
        end
    end)
end)
