-- luacheck: std +busted
local Build = require("helpers/build")
local FakeTransport = require("helpers/fake_transport")
local Delivery = require("apps/margin/bookorbit/delivery")
local sha2 = require("ffi/sha2")

-- Partial MD5 of an in-memory string, the way fs.lua computes it for files.
local function partialMD5(data)
    local update = sha2.md5()
    for i = -1, 10 do
        local offset = i < 0 and 0 or bit.lshift(1024, 2 * i)
        if offset >= #data then break end
        update(data:sub(offset + 1, offset + 1024))
    end
    return update()
end

-- A fake download route with Range / If-Range like BookOrbit's delivery path.
local function serveFile(fake, file_id, data, opts)
    opts = opts or {}
    local etag = opts.etag or '"etag-1"'
    fake:on("GET", "/api/v1/koreader/plugin/catalog/files/" .. file_id .. "/download", function(req)
        if opts.on_request then opts.on_request(req) end
        local headers = { ["x-bookorbit-file-hash"] = opts.hash or partialMD5(data), etag = etag,
            ["content-type"] = "application/epub+zip" }
        local range = req.headers.range
        local if_range = req.headers["if-range"]
        if opts.ignore_range or not req.query.variant or not range or (if_range and if_range ~= etag) then
            headers["content-length"] = tostring(#data)
            return { status = 200, headers = headers, body = data, cut = opts.cut_full }
        end
        local first, last = range:match("bytes=(%d+)%-(%d*)")
        first = tonumber(first)
        last = math.min(tonumber(last) or #data - 1, #data - 1)
        if first >= #data then return { status = 416, headers = {} } end
        local slice = data:sub(first + 1, last + 1)
        headers["content-range"] = string.format("bytes %d-%d/%d", first, last, #data)
        headers["content-length"] = tostring(#slice)
        if opts.cut_at and first <= opts.cut_at and opts.cut_at <= last then
            opts.cut_at = nil
            return { status = 206, headers = headers, chunks = { slice:sub(1, 10) }, cut = true }
        end
        return { status = 206, headers = headers, body = slice }
    end)
end

describe("Margin BookOrbit catalogue", function()
    local fake, svc, env, dir

    before_each(function()
        fake = FakeTransport.new()
        Build.withCapabilities(fake)
        dir = Build.tempdir()
        svc, env = Build.service({ transport = fake, download_dir = dir .. "/Books" })
    end)

    after_each(function() Build.rmrf(dir) end)

    it("fetches the dashboard and book lists with query params", function()
        fake:on("GET", "/api/v1/koreader/plugin/catalog/dashboard", function()
            return { status = 200, body = { continueReading = { { id = 1, title = "A" } }, discover = {} } }
        end)
        fake:on("GET", "/api/v1/koreader/plugin/catalog/books", function(req)
            return { status = 200, body = { items = {}, total = 0, page = tonumber(req.query.page), hasNext = false } }
        end)
        local dashboard = assert(svc.catalog:dashboard())
        assert.are.equal("A", dashboard.continueReading[1].title)
        local page = assert(svc.catalog:books({ page = 2, size = 20, sort = "title", readStatus = "finished" }))
        assert.are.equal(2, page.page)
        local req = fake:last("GET", "/api/v1/koreader/plugin/catalog/books")
        assert.are.same({ page = "2", size = "20", sort = "title", readStatus = "finished" }, req.query)
        assert.are.equal("reader", req.headers["x-auth-user"])
    end)

    it("reads genres with the API key, page after page", function()
        fake:on("GET", "/api/v1/genres", function(req)
            return { status = 200, body = { items = { { id = 7 + req.query.page, name = "G", bookCount = 1 } }, total = 2 } }
        end)
        fake:on("POST", "/api/v1/genres/8/books/query", function()
            return { status = 200, body = { items = { { id = 3 }, { id = 1 } }, total = 2 } }
        end)
        local genres = assert(svc.catalog:genres())
        assert.are.same({ 7, 8 }, { genres[1].id, genres[2].id })
        assert.is_not_nil(fake:last().headers.authorization)
        assert.are.same({ 3, 1 }, assert(svc.catalog:genreBooks(8)))
        assert.are.equal(1, fake:count("POST", "/api/v1/genres/8/books/query"))
    end)

    it("sends excludeIds lists as POST books/query", function()
        fake:on("POST", "/api/v1/koreader/plugin/catalog/books/query", function(req)
            return { status = 200, body = { items = {}, total = 0, echo = req.body } }
        end)
        local page = assert(svc.catalog:books({ excludeIds = { 3, 4 }, size = 10 }))
        assert.are.same({ 3, 4 }, page.echo.excludeIds)
    end)

    it("passes deviceId for book detail and clears a rating with JSON null", function()
        fake:on("GET", "/api/v1/koreader/plugin/catalog/books/(%d+)", function(req, id)
            return { status = 200, body = { id = tonumber(id), files = {}, device = req.query.deviceId } }
        end)
        fake:on("PUT", "/api/v1/koreader/plugin/catalog/books/(%d+)/rating", function(req)
            return { status = 200, body = { raw = req.raw_body } }
        end)
        fake:on("PUT", "/api/v1/koreader/plugin/catalog/books/(%d+)/read%-status", function(req)
            return { status = 200, body = { readStatus = req.body.status } }
        end)
        assert.are.equal(svc:device().id, svc.catalog:book(7).device)
        assert.are.equal('{"rating":null}', svc.catalog:setRating(7, nil).raw)
        assert.are.equal('{"rating":4}', svc.catalog:setRating(7, 4).raw)
        assert.is_nil(svc.catalog:setRating(7, 6))
        assert.are.equal("read", svc.catalog:setReadStatus(7, "read").readStatus)
        assert.is_nil(svc.catalog:setReadStatus(7, "finished"))
    end)

    it("walks every manifest page and restarts once when asked", function()
        local calls = 0
        fake:on("GET", "/api/v1/koreader/plugin/catalog/manifest", function(req)
            calls = calls + 1
            if calls == 2 then return { status = 200, body = { items = {}, restartRequired = true } } end
            if req.query.cursor == "c2" then
                return { status = 200, body = { items = { { id = 3 } }, hasNext = false, manifestVersion = "v1" } }
            end
            return { status = 200, body = { items = { { id = 1 }, { id = 2 } }, hasNext = true, nextCursor = "c2" } }
        end)
        local seen = {}
        local result = assert(svc.catalog:manifestAll({ size = 2 }, function(book) table.insert(seen, book.id) end))
        assert.are.same({ 1, 2, 1, 2, 3 }, seen)
        assert.are.equal("v1", result.manifest_version)
    end)

    it("caches thumbnails and revalidates with If-None-Match", function()
        fake:on("GET", "/api/v1/koreader/plugin/catalog/books/9/thumbnail", function(req)
            if req.headers["if-none-match"] == '"100"' then return { status = 304, headers = {} } end
            return { status = 200, headers = { etag = '"100"', ["content-type"] = "image/jpeg" }, body = "JPEGDATA" }
        end)
        local path = dir .. "/covers/9.jpg"
        local first = assert(svc.catalog:thumbnail(9, path))
        assert.is_true(first.changed)
        assert.are.equal("JPEGDATA", env.fs:read(path))
        local second = assert(svc.catalog:thumbnail(9, path))
        assert.is_false(second.changed)
        assert.are.equal('"100"', fake:last("GET", "/api/v1/koreader/plugin/catalog/books/9/thumbnail").headers["if-none-match"])
    end)
end)

describe("Margin BookOrbit delivery", function()
    local fake, svc, env, dir
    local data = string.rep("0123456789abcdef", 1200) -- 19200 bytes
    local file = { id = 11, format = "epub", sizeBytes = #data, downloadVariant = "original" }

    before_each(function()
        fake = FakeTransport.new()
        Build.withCapabilities(fake)
        dir = Build.tempdir()
        svc, env = Build.service({ transport = fake, download_dir = dir .. "/Books" })
        Delivery.CHUNK_BYTES = 5000
    end)

    after_each(function()
        Delivery.CHUNK_BYTES = 4 * 1024 * 1024
        Build.rmrf(dir)
    end)

    it("downloads in ranged chunks, verifies the hash and records the library map", function()
        serveFile(fake, 11, data)
        local result = assert(svc.delivery:download({ book_id = 5, file = file, book = { id = 5, title = "Dune", authors = { "Frank Herbert" } } }))
        assert.are.equal(dir .. "/Books/Frank Herbert - Dune.epub", result.path)
        assert.are.equal(data, env.fs:read(result.path))
        assert.are.equal(partialMD5(data), result.hash)
        assert.are.equal(4, fake:count("GET", "/api/v1/koreader/plugin/catalog/files/11/download"))
        assert.are.equal("original", fake:last().query.variant)
        assert.is_false(env.fs:exists(result.path .. ".part"))
        local entry = svc.delivery:byBook(5)
        assert.are.equal(11, entry.file_id)
        assert.are.equal(result.hash, svc.delivery:byHash(result.hash).hash)
        assert.are.equal(entry, svc.delivery:byPath(result.path))
        -- A second call is a no-op.
        local again = assert(svc.delivery:download({ book_id = 5, file = file, path = result.path }))
        assert.is_true(again.already)
    end)

    it("resumes from the last complete chunk after a cut connection", function()
        local served = { cut_at = 12000 }
        serveFile(fake, 11, data, served)
        local path = dir .. "/Books/x.epub"
        local _, err = svc.delivery:download({ book_id = 5, file = file, path = path })
        assert.are.equal("network", err.kind)
        assert.are.equal(10000, env.fs:size(path .. ".part"))
        local result = assert(svc.delivery:download({ book_id = 5, file = file, path = path }))
        assert.are.equal(data, env.fs:read(result.path))
        local last_range = fake:last().headers.range
        assert.are.equal("bytes=15000-19999", last_range)
        assert.are.equal('"etag-1"', fake:last().headers["if-range"])
    end)

    it("starts over when the file changed on the server (If-Range mismatch)", function()
        serveFile(fake, 11, data, { cut_at = 7000 })
        local path = dir .. "/Books/y.epub"
        assert.is_nil(svc.delivery:download({ book_id = 5, file = file, path = path }))
        local changed = string.rep("Z", #data)
        fake = FakeTransport.new()
        Build.withCapabilities(fake)
        serveFile(fake, 11, changed, { etag = '"etag-2"' })
        svc.http.transport = fake
        local result = assert(svc.delivery:download({ book_id = 5, file = file, path = path }))
        assert.are.equal(changed, env.fs:read(result.path))
    end)

    it("handles servers that ignore ranges", function()
        serveFile(fake, 11, data, { ignore_range = true })
        local result = assert(svc.delivery:download({ book_id = 5, file = file, path = dir .. "/Books/z.epub" }))
        assert.are.equal(data, env.fs:read(result.path))
    end)

    it("rejects a download whose hash does not match and leaves nothing behind", function()
        serveFile(fake, 11, data, { hash = string.rep("0", 32) })
        local path = dir .. "/Books/bad.epub"
        local _, err = svc.delivery:download({ book_id = 5, file = file, path = path })
        assert.are.equal("hash_mismatch", err.kind)
        assert.is_false(env.fs:exists(path))
        assert.is_false(env.fs:exists(path .. ".part"))
        assert.is_nil(svc.delivery:byFile(11))
    end)

    it("asks the connectivity policy first and exposes the size", function()
        serveFile(fake, 11, data)
        local seen
        svc.ctx.policy = { allowDownload = function(info) seen = info return false, "waiting_for_wifi" end }
        local _, err = svc.delivery:download({ book_id = 5, file = file, path = dir .. "/Books/p.epub" })
        assert.are.equal("deferred", err.kind)
        assert.are.equal("waiting_for_wifi", err.reason)
        assert.are.equal(#data, seen.size_bytes)
        assert.are.equal(0, fake:count("GET", "/api/v1/koreader/plugin/catalog/files/11/download"))
        local forced = assert(svc.delivery:download({ book_id = 5, file = file, path = dir .. "/Books/p.epub", force = true }))
        assert.are.equal(#data, forced.size)
    end)

    it("downloads a whole book by id, picking the readable file", function()
        serveFile(fake, 12, data)
        fake:on("GET", "/api/v1/koreader/plugin/catalog/books/6", function()
            return { status = 200, body = { id = 6, title = "T", authors = {}, files = {
                { id = 13, format = "m4b", role = "content", durationSeconds = 100, sizeBytes = 5 },
                { id = 14, format = "pdf", role = "content", sizeBytes = 5 },
                { id = 11, format = "epub", role = "content", sizeBytes = 5 },
                { id = 12, format = "epub", role = "primary", sizeBytes = #data, downloadVariant = "original" },
            } } }
        end)
        local result = assert(svc.delivery:downloadBook(6))
        assert.are.equal(12, result.file_id)
        assert.are.equal(dir .. "/Books/T.epub", result.path)
        assert.truthy(svc.delivery:removeDownload(12))
        assert.is_false(env.fs:exists(result.path))
        assert.is_nil(svc.delivery:byBook(6))
    end)

    it("does not send a variant to servers without readAloudDeliveryVariants", function()
        local old = FakeTransport.new()
        Build.withCapabilities(old, { "catalogBulkManifest" })
        serveFile(old, 11, data)
        svc.http.transport = old
        svc.capabilities:reset()
        local result = assert(svc.delivery:download({ book_id = 5, file = file, path = dir .. "/Books/v.epub" }))
        assert.are.equal(data, env.fs:read(result.path))
        assert.is_nil(old:last().query.variant)
        assert.is_nil(old:last().headers.range)
    end)
end)
