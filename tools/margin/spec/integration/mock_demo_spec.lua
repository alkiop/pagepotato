-- luacheck: std +busted
-- The service against the mock server's --demo library. Skipped without Pillow.
local Build = require("helpers/build")
local Requests = require("apps/margin/bookorbit/requests")
local Transport = require("apps/margin/bookorbit/transport_luasocket")

describe("Margin BookOrbit service against the demo library", function()
    if os.execute("python3 -c 'import PIL' 2>/dev/null") ~= 0 then
        pending("needs Pillow (pip install Pillow)")
        return
    end
    local handle, pid, svc, dir

    setup(function()
        handle = assert(io.popen("echo $$; exec python3 tools/margin/mock-bookorbit/server.py --demo", "r"))
        pid = handle:read("*l")
        local port = assert(handle:read("*l"), "demo server did not start")
        dir = Build.tempdir()
        svc = Build.service({
            transport = Transport.new(), server = "http://127.0.0.1:" .. port, download_dir = dir, store_path = dir .. "/store.json",
        })
    end)
    teardown(function()
        os.execute("kill " .. pid)
        handle:close()
        Build.rmrf(dir)
    end)

    local function titles(params)
        local list = {}
        for _, book in ipairs(assert(svc.catalog:books(params)).items) do table.insert(list, book.title) end
        return list
    end

    it("pages, sorts, searches and filters", function()
        local first = assert(svc.catalog:books({ size = 5 }))
        assert.are.equal("The War of the Worlds", first.items[1].title)
        assert.is_true(first.total >= 30 and first.hasNext)
        assert.are_not.equal(first.items[1].id, assert(svc.catalog:books({ size = 5, page = 2 })).items[1].id)
        assert.are.same({ "Jane Eyre" }, titles({ q = "bronte" }))
        for _, book in ipairs(assert(svc.catalog:books({ readStatus = "finished", size = 100 })).items) do
            assert.is_truthy(book.readStatus == "read" or book.readStatus == "abandoned")
        end
        assert.is_nil((svc.catalog:books({ limit = 5 }))) -- not a BookOrbit parameter: 400, like the real server
    end)

    it("groups books by series and collection", function()
        for _, entry in ipairs(assert(svc.catalog:section("series")).items) do
            local page = assert(svc.catalog:books({ seriesId = entry.seriesId, sort = "series" }))
            assert.are.equal(entry.count, page.total)
            assert.are.equal("1", page.items[1].seriesIndex)
        end
        for _, entry in ipairs(assert(svc.catalog:section("collections")).items) do
            assert.are.equal(entry.count, assert(svc.catalog:books({ collectionId = entry.id })).total)
        end
    end)

    it("has genres, a streak and goals that can be changed", function()
        local genre = assert(svc.catalog:genres())[1]
        assert.are.equal(genre.bookCount, #assert(svc.catalog:genreBooks(genre.id)))
        svc.ctx.clock.t = os.time()
        assert(svc.goals:refresh())
        local goals = svc.goals:summary()
        assert.are.equal(6, goals.streak)
        assert.is_true(goals.year_minutes > goals.week_minutes and goals.finished > 0)
        assert(svc.goals:setYearlyGoal(24))
        assert(svc.goals:refresh())
        assert.are.equal(24, svc.goals:summary().goal)
    end)

    it("serves covers, and none for books without one", function()
        local walden = assert(svc.catalog:books({ q = "walden" })).items[1]
        assert.is_false(walden.hasCover)
        assert.are.equal("not_found", select(2, svc.catalog:thumbnail(walden.id, dir .. "/none.jpg")).kind)
        assert.is_true(assert(svc.catalog:thumbnail(1, dir .. "/1.jpg")).changed)
        assert.is_false(assert(svc.catalog:thumbnail(1, dir .. "/1.jpg")).changed)
    end)

    it("has requests in every state a reader sees and search results that match", function()
        local seen = {}
        for _, item in ipairs(assert(svc.requests:list({ limit = 50 })).items) do seen[(Requests.describe(item))] = true end
        assert.are.same({ Waiting = true, Approved = true, ["On its way"] = true, ["Being checked"] = true, Ready = true,
            Declined = true, ["Couldn't get it"] = true, Cancelled = true }, seen)
        local found = assert(svc.requests:search({ title = "emma", author = "austen" })).candidates
        assert.are.equal(1, #found)
        assert.are.equal("Emma", found[1].title)
        assert.are.equal(0, #assert(svc.requests:search({ title = "no such book" })).candidates)
        assert.are.equal(0, #assert(svc.requests:search({ title = "austen" })).candidates)
        assert.is_true(#assert(svc.requests:search({ author = "austen" })).candidates > 1)
        local owned = assert(svc.requests:search({ title = "dracula" })).candidates[1]
        assert.is_number(assert(svc.requests:candidateAvailability(owned)).ownedBookId)
    end)

    it("offers positions and highlights made elsewhere, and follows progress from here", function()
        local book = assert(svc.catalog:books({ q = "moby" })).items[1]
        local hash = assert(svc.delivery:downloadBook(book.id)).hash
        assert.are.equal(0.13, assert(svc.progress:fetch(hash)).percentage)
        local list = {}
        local result = assert(svc.annotations:exchange({
            hash = hash, annotations = list, apply = function(changes) return svc.annotations:applyToList(list, changes) end,
        }))
        assert.are.equal(2, result.applied)
        assert.are.equal("Call me Ishmael.", list[1].text)
        assert(svc.progress:push(hash, 0.5, "/body/DocFragment[9]", os.time()))
        assert.are.equal(50, assert(svc.catalog:book(book.id)).progressPercentage)
        assert.are.equal(book.id, assert(svc.catalog:dashboard()).continueReading[1].id)
    end)
end)
