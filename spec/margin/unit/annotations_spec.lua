-- luacheck: std +busted
local Build = require("helpers/build")
local FakeTransport = require("helpers/fake_transport")
local Annotations = require("apps/margin/bookorbit/annotations")
local md5 = require("ffi/sha2").md5

local HASH = string.rep("cd", 16)

local function highlight(n, fields)
    local item = {
        datetime = string.format("2026-12-01 10:%02d:00", n),
        drawer = "lighten",
        text = "passage " .. n,
        chapter = "Chapter 1",
        pageno = n,
        pos0 = "/body/DocFragment[2]/body/p[" .. n .. "]/text().0",
        pos1 = "/body/DocFragment[2]/body/p[" .. n .. "]/text().20",
    }
    for key, value in pairs(fields or {}) do item[key] = value end
    return item
end

describe("Margin BookOrbit annotations", function()
    local fake, svc, exchanges, acks, server_queue

    before_each(function()
        fake = FakeTransport.new()
        Build.withCapabilities(fake)
        exchanges, acks, server_queue = {}, {}, {}
        fake:on("POST", "/api/v1/koreader/plugin/annotations/exchange", function(req)
            table.insert(exchanges, req.body.books[1])
            local to_apply = table.remove(server_queue, 1) or { add = {}, edit = {}, delete = {} }
            return { status = 200, body = { results = { {
                hash = req.body.books[1].hash, bookId = 42, applied = #req.body.books[1].changes,
                toApply = to_apply, more = #server_queue > 0,
            } }, unmatched = {}, positionIncompatible = {} } }
        end)
        fake:on("POST", "/api/v1/koreader/plugin/annotations/exchange%-ack", function(req)
            table.insert(acks, req.body.books[1])
            return { status = 200, body = { results = { { hash = req.body.books[1].hash, acked = true } }, unmatched = {} } }
        end)
        svc = Build.service({ transport = fake })
    end)

    it("keys annotations by md5(datetime|pos0)", function()
        assert.are.equal(md5("2026-12-01 10:00:00|/x"), svc.annotations:buildKey("2026-12-01 10:00:00", "/x"))
    end)

    it("normalises KOReader annotations to the wire shape", function()
        local list = Annotations.normalize({
            highlight(1, { note = "a note", datetime_updated = "2026-12-02 09:00:00" }),
            { datetime = "2026-12-01 10:00:00", page = "/body/x", pos0 = nil }, -- dog-ear bookmark: skipped
            (function() local bookmark = highlight(2) bookmark.drawer = nil return bookmark end)(),
            highlight(3, { pos0 = { page = 4, x = 1.234, y = 5 }, pos1 = { page = 4, x = 9, y = 9 } }),
        })
        assert.are.equal(2, #list)
        assert.are.equal("2026-12-02 09:00:00", list[1].datetimeUpdated)
        assert.are.equal("xpointer", list[1].posFormat)
        assert.are.equal('{"page":4,"x":1.23,"y":5.00}', list[2].pos0)
        assert.are.equal("pdf", list[2].posFormat)
    end)

    it("uploads the full key list and only changes past the watermark", function()
        local local_list = { highlight(1), highlight(2) }
        local result = assert(svc.annotations:exchange({ hash = HASH, annotations = local_list }))
        assert.are.equal(2, result.uploaded)
        assert.are.equal(2, #exchanges[1].keys)
        assert.is_true(exchanges[1].keysComplete)
        assert.are.equal(md5(local_list[1].datetime .. "|" .. local_list[1].pos0), exchanges[1].keys[1].k)

        table.insert(local_list, highlight(3))
        result = assert(svc.annotations:exchange({ hash = HASH, annotations = local_list }))
        assert.are.equal(1, result.uploaded)
        assert.are.equal(3, #exchanges[2].keys)
        assert.are.equal("passage 3", exchanges[2].changes[1].text)
        assert.are.equal(42, svc.annotations:bookState(HASH).bookId)
    end)

    it("uploads a rewritten note even though KOReader did not restamp it", function()
        local item = highlight(1, { note = "first" })
        assert(svc.annotations:exchange({ hash = HASH, annotations = { item } }))
        item.note = "second"
        assert(svc.annotations:exchange({ hash = HASH, annotations = { item } }))
        assert.are.equal(1, #exchanges[2].changes)
        assert.are.equal("second", exchanges[2].changes[1].note)
        assert.truthy(exchanges[2].changes[1].datetimeUpdated)
    end)

    it("chunks uploads by 50 and sends keys only once", function()
        local list = {}
        for i = 1, 59 do table.insert(list, highlight(i)) end
        local result = assert(svc.annotations:exchange({ hash = HASH, annotations = list }))
        assert.are.equal(59, result.uploaded)
        assert.are.equal(2, #exchanges)
        assert.are.equal(50, #exchanges[1].changes)
        assert.are.equal(9, #exchanges[2].changes)
        assert.are.equal(0, #exchanges[2].keys)
        assert.is_false(exchanges[2].keysComplete)
    end)

    it("applies server changes, acks them, follows `more`, and does not echo them back", function()
        local list = { highlight(1) }
        server_queue = {
            { add = { { serverId = 7, version = 1, datetime = "2026-12-03 08:00:00", datetimeUpdated = "2026-12-03 08:00:00",
                drawer = "underscore", text = "from iOS", posFormat = "xpointer", pos0 = "/body/p[9]", pos1 = "/body/p[9].5", pageno = 9 } },
              edit = {}, delete = {} },
            { add = {}, edit = { { serverId = 8, version = 2, datetime = list[1].datetime, text = "passage 1", pos0 = list[1].pos0,
                note = "edited on web", datetimeUpdated = "2026-12-03 09:00:00" } }, delete = {} },
        }
        local result = assert(svc.annotations:exchange({
            hash = HASH, annotations = list,
            apply = function(to_apply) return svc.annotations:applyToList(list, to_apply) end,
        }))
        assert.are.equal(2, result.applied)
        assert.are.equal(2, result.unverified) -- both wait for verification on the next open
        assert.are.equal(2, #acks)
        assert.are.equal(7, acks[1].applied[1].serverId)
        assert.are.equal("applied", acks[1].applied[1].status)
        assert.is_false(acks[1].applied[1].verified)
        assert.are.equal(2, #list)
        assert.are.equal("edited on web", list[1].note)
        assert.are.equal("from iOS", list[2].text)
        assert.is_true(list[2].bookorbit_pending_verification)

        -- Next exchange: the applied copies are not uploaded again.
        list[2].bookorbit_pending_verification = nil
        assert(svc.annotations:exchange({ hash = HASH, annotations = list }))
        assert.are.equal(0, #exchanges[#exchanges].changes)
    end)

    it("deletes locally what was deleted elsewhere and acks unknown ids", function()
        local list = { highlight(1), highlight(2) }
        server_queue = { { add = {}, edit = {}, delete = {
            { serverId = 3, datetime = list[2].datetime, text = list[2].text, pos0 = list[2].pos0 },
            { serverId = 4, datetime = "2020-01-01 00:00:00", text = "gone", pos0 = "/nowhere" },
        } } }
        local result = assert(svc.annotations:exchange({
            hash = HASH, annotations = list,
            apply = function(to_apply) return svc.annotations:applyToList(list, to_apply) end,
        }))
        assert.are.equal(1, #list)
        assert.are.equal(2, result.deleted)
        assert.are.equal(2, #acks[1].deleted)
    end)

    it("leaves server changes pending when no applier is given", function()
        server_queue = { { add = { { serverId = 1, posFormat = "xpointer", pos0 = "/p", datetime = "2026-12-03 08:00:00" } }, edit = {}, delete = {} } }
        local result = assert(svc.annotations:exchange({ hash = HASH, annotations = {} }))
        assert.truthy(result.remote_pending)
        assert.are.equal(0, #acks)
    end)

    it("marks unmatched and position-incompatible books", function()
        fake:replace("POST", "/api/v1/koreader/plugin/annotations/exchange", function()
            return { status = 200, body = { results = {}, unmatched = { HASH }, positionIncompatible = {} } }
        end)
        local _, err = svc.annotations:exchange({ hash = HASH, annotations = { highlight(1) } })
        assert.are.equal("unmatched", err.reason)
        assert.is_true(svc.annotations:bookState(HASH).unmatched)

        fake:replace("POST", "/api/v1/koreader/plugin/annotations/exchange", function()
            return { status = 200, body = { results = {}, unmatched = {}, positionIncompatible = { HASH } } }
        end)
        local result = assert(svc.annotations:exchange({ hash = HASH, annotations = { highlight(1) } }))
        assert.is_true(result.incompatible)
        local calls = fake:count("POST", "/api/v1/koreader/plugin/annotations/exchange")
        assert(svc.annotations:exchange({ hash = HASH, annotations = { highlight(1) } }))
        assert.are.equal(calls, fake:count("POST", "/api/v1/koreader/plugin/annotations/exchange"))
    end)

    it("sends sidecarState only to servers that support it", function()
        assert(svc.annotations:exchange({ hash = HASH, annotations = {}, sidecar_state = "new" }))
        assert.are.equal("new", exchanges[1].sidecarState)
        assert.is_true(exchanges[1].keysComplete)

        local old = FakeTransport.new()
        Build.withCapabilities(old, { "catalogBulkManifest" })
        for _, route in ipairs(fake.routes) do
            if not route.pattern:find("version", 1, true) then table.insert(old.routes, route) end
        end
        svc.http.transport = old
        svc.capabilities:reset()
        assert(svc.annotations:exchange({ hash = string.rep("ef", 16), annotations = {}, sidecar_state = "new" }))
        assert.is_nil(exchanges[2].sidecarState)
        assert.is_false(exchanges[2].keysComplete)
    end)

    it("asks which books have pending server changes", function()
        fake:on("POST", "/api/v1/koreader/plugin/annotations/pending", function(req)
            return { status = 200, body = { pending = { req.body.hashes[2] } } }
        end)
        local pending = assert(svc.annotations:pending({ "a", "b", "c" }))
        assert.is_true(pending.b)
        assert.is_nil(pending.a)
    end)
end)
