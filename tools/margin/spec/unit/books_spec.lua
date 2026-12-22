-- luacheck: std +busted
-- books.lua with KOReader's few modules replaced; frontend/util.lua is the real one.
local Build = require("helpers/build")
local FakeTransport = require("helpers/fake_transport")
local Requests = require("apps/margin/bookorbit/requests")

local STUBS = {
    ["ffi/utf8proc"] = { lowercase = string.lower },
    ["libs/libkoreader-lfs"] = {},
    ["gettext"] = setmetatable({}, { __call = function(_, text) return text end }),
    ["ffi/util"] = { realpath = function(path) return path end },
}

describe("Library index", function()
    local Books, books, fake, svc, dir, online, saved, catalogue

    setup(function()
        saved = {}
        for name, stub in pairs(STUBS) do
            saved[name] = package.loaded[name] or false
            package.loaded[name] = stub
        end
    end)
    teardown(function()
        for name in pairs(STUBS) do package.loaded[name] = saved[name] or nil end
        for _, name in ipairs({ "datastorage", "util", "apps/margin/books" }) do package.loaded[name] = nil end
    end)

    before_each(function()
        dir = Build.tempdir()
        package.loaded["datastorage"] = {
            getDataDir = function() return dir end, getSettingsDir = function() return dir end,
        }
        package.loaded["apps/margin/books"] = nil
        Books = require("apps/margin/books")
        catalogue = {
            { id = 1, title = "The Zebra", authors = { "Ann Young" }, addedAt = "2026-01-01", seriesName = "Beasts", seriesIndex = 10 },
            { id = 2, title = "An Apple", authors = { "Bo Adams" }, addedAt = "2026-01-03", progressPercentage = 40, lastReadAt = "2026-02-01" },
            { id = 3, title = "Beowulf", authors = {}, addedAt = "2026-01-02", readStatus = "read", progressPercentage = 100 },
            { id = 4, title = "Crow", authors = { "Cy Young" }, addedAt = "2026-01-04", seriesName = "Beasts", seriesIndex = 2 },
        }
        fake = Build.withCapabilities(FakeTransport.new())
        fake:on("GET", "/api/v1/koreader/plugin/catalog/books", function(req)
            local items = catalogue
            if req.query.collectionId then items = { catalogue[1], catalogue[3] } end
            return { status = 200, body = { items = items, hasNext = false } }
        end)
        fake:on("GET", "/api/v1/koreader/plugin/catalog/sections/collections", function()
            return { status = 200, body = { items = { { id = "9", title = "Winter", count = 2 }, { id = "8", title = "Empty", count = 0 } } } }
        end)
        online = true
        svc = Build.service({ transport = fake, network = { isOnline = function() return online end } })
        books = Books.new(svc)
        assert(books:refresh())
    end)
    after_each(function() Build.rmrf(dir) end)

    local function ids(opts)
        local out = {}
        for _, book in ipairs(books:list(opts)) do table.insert(out, book.id) end
        return table.concat(out, " ")
    end

    it("sorts without articles, by last name, and authorless books last", function()
        assert.are.equal("2 4 3 1", ids{ sort = "recent" })
        assert.are.equal("4 2 3 1", ids{ sort = "added" })
        assert.are.equal("2 3 4 1", ids{ sort = "title" })
        assert.are.equal("2 1 4 3", ids{ sort = "author" })
        assert.are.equal("4 1", ids{ series = "Beasts", sort = "series" })
    end)

    it("filters by state, text and collection", function()
        assert.are.equal("3", ids{ filter = "finished" })
        assert.are.equal("2", ids{ filter = "reading" })
        assert.are.equal("", ids{ filter = "device" })
        assert.are.equal("2 4 3 1", ids{ filter = "cloud" })
        assert.are.equal("4 1", ids{ q = "young", sort = "added" })
        assert.are.equal("4 1", ids{ q = "beasts", sort = "added" })
        assert.are.equal("", ids{ q = "%a" })
        local lists = books:collections()
        assert.are.equal("Empty", lists[1].title)
        assert.are.equal(2, lists[2].count)
        assert.are.equal("3 1", ids{ ids = lists[2].ids })
        assert.are.same({ { title = "Beasts", series = "Beasts", count = 2 } }, books:series())
    end)

    it("keeps the index and collections across a restart and a failed refresh", function()
        fake:setOffline(true)
        assert.is_nil(books:refresh())
        books = Books.new(svc)
        assert.are.equal("2 4 3 1", ids())
        assert.are.equal(2, books:collections()[2].count)
    end)

    it("shows a fulfilled request as new until it is opened, once", function()
        assert.is_false(books:get(4).is_new)
        books:markNew(4)
        assert.is_true(books:get(4).is_new)
        assert(books:refresh())
        assert.is_true(books:get(4).is_new)
        books:markOpened(4)
        books:markNew(4)
        assert.is_false(books:get(4).is_new)
        books:markOpened(1)
        books:markNew(1)
        assert.is_false(books:get(1).is_new)
    end)

    it("queues a read status offline, shows it at once, and sends it later", function()
        online = false
        assert.is_true(books:setFinished(2, true))
        assert.is_true(books:get(2).finished)
        assert.are.equal("2 3", ids{ filter = "finished" })
        local sent
        fake:on("PUT", "/api/v1/koreader/plugin/catalog/books/2/read%-status", function(req)
            sent = req.body.status
            catalogue[2].readStatus = sent
            return { status = 200, body = { readStatus = sent } }
        end)
        svc.outbox:drain()
        assert.are.equal("read", sent)
        assert(books:refresh())
        assert.is_true(books:get(2).finished)
        online = true
        assert.is_true(books:setFinished(2, false))
        assert.are.equal(0, svc.outbox:count())
        assert.are.equal(0, books:get(2).percent)
        assert.are.equal("", ids{ filter = "reading" })
    end)

    it("does not queue what the server refuses", function()
        local ok, err = books:setFinished(2, true) -- no such route: 404
        assert.is_nil(ok)
        assert.are.equal("not_found", err.kind)
        assert.is_false(books:get(2).finished)
    end)

    it("remembers the server's picks and a genre's books for offline", function()
        fake:on("GET", "/api/v1/koreader/plugin/catalog/dashboard/discover", function()
            return { status = 200, body = { discover = { { id = 3 }, { id = 99 }, { id = 1 } } } }
        end)
        fake:on("GET", "/api/v1/genres", function()
            return { status = 200, body = { items = { { id = 5, name = "Horror", bookCount = 1 } }, total = 1 } }
        end)
        fake:on("POST", "/api/v1/genres/5/books/query", function()
            return { status = 200, body = { items = { { id = 4 } }, total = 1 } }
        end)
        assert(books:refresh())
        local picks = books:discover()
        assert.are.equal("3 1", picks[1].id .. " " .. picks[2].id) -- 99 has left the library
        assert.are.equal("Horror", books:genres()[1].name)
        online = false
        assert.is_nil(books:genreIds(5))
        online = true
        assert.are.equal("4", ids{ ids = books:genreIds(5) })
        online = false
        assert.are.same({ [4] = true }, books:genreIds(5))
    end)

    it("cuts long file names between characters", function()
        svc.ctx.download_dir = dir
        for _, title in ipairs({ ("猫"):rep(60), "a" .. ("猫"):rep(60), ("é"):rep(90), ("a"):rep(200) }) do
            local name = svc.delivery:defaultPath({ title = title }, { id = 1, format = "epub" }):sub(#dir + 2, -6)
            assert.is_true(#name <= 120 and #name >= 117)
            assert.are.equal(title:sub(1, #name), name)
            assert.is_nil(title:sub(#name + 1, #name + 1):match("[\128-\191]"))
        end
    end)

    it("turns publisher HTML into paragraphs", function()
        local plain = Books.plainText
        assert.are.equal("One & two\nthree\n\nFour…", plain('<p class="x">One &amp;  two<br/>three</p>\n<p>Four&hellip;</p>'))
        assert.are.equal("A\n\n• b\n• c", plain("<div>A</div><ul><li>b</li><li>c</li></ul>"))
        assert.are.equal("Hi there", plain("&lt;p&gt;Hi <!-- x -->&nbsp;there&lt;/p&gt;"))
        assert.are.equal("Text", plain("<style>p { x }</style><b>Text</b>"))
        assert.are.equal("a < b\n\nc", plain("a < b\r\n\r\n\r\nc"))
        assert.are.equal("", plain(nil))
    end)

    it("shows one search result per book, whoever describes it", function()
        local groups = Requests.group({
            { provider = "a", providerId = "1", title = "Emma", authors = { "Jane Austen" } },
            { provider = "b", providerId = "2", title = "EMMA.", authors = { "Jane  Austen" } },
            { provider = "b", providerId = "3", title = "Emma", authors = { "Someone Else" } },
            { provider = "b", providerId = "4" },
        })
        assert.are.equal(2, #groups)
        assert.are.equal("2", groups[1].others[1].providerId)
    end)
end)
