-- luacheck: std +busted
local Url = require("apps/margin/bookorbit/url")
local Sse = require("apps/margin/bookorbit/sse")

describe("Margin BookOrbit url", function()
    it("normalises server addresses like the official plugin", function()
        assert.are.equal("https://books.example.com/api/v1", Url.normalizeServerUrl("https://books.example.com"))
        assert.are.equal("https://books.example.com/api/v1", Url.normalizeServerUrl(" https://books.example.com/ "))
        assert.are.equal("https://books.example.com/api/v1", Url.normalizeServerUrl("https://books.example.com/api/v1/"))
        assert.are.equal("https://books.example.com/api/v1", Url.normalizeServerUrl("https://books.example.com/api/v1/koreader"))
        assert.are.equal("http://10.0.0.2:6060/books/api/v1", Url.normalizeServerUrl("http://10.0.0.2:6060/books"))
    end)

    it("rejects addresses that are not plain http(s)", function()
        assert.is_nil(Url.normalizeServerUrl("books.example.com"))
        assert.is_nil(Url.normalizeServerUrl("ftp://books.example.com"))
        assert.is_nil(Url.normalizeServerUrl("https://books.example.com/?x=1"))
        assert.is_nil(Url.normalizeServerUrl("https://books.example.com/#top"))
        assert.is_nil(Url.normalizeServerUrl("https://user:pw@books.example.com"))
        assert.is_nil(Url.normalizeServerUrl("https://books example.com"))
        assert.is_nil(Url.normalizeServerUrl("https://books.example.com:99999"))
        assert.is_nil(Url.normalizeServerUrl(nil))
    end)

    it("builds sorted, encoded query strings", function()
        assert.are.equal("/b?a=1&q=caf%C3%A9%20au%20lait&z=true",
            Url.query("/b", { z = true, a = 1, q = "café au lait", empty = "" }))
        assert.are.equal("/b?ids=1&ids=2", Url.query("/b", { ids = { 1, 2 } }))
        assert.are.equal("/b", Url.query("/b", {}))
    end)

    it("follows only same-host redirects, and only upgrades the scheme", function()
        local base = "http://books.test/api/v1/x"
        assert.are.equal("http://books.test/api/v1/y", Url.safeRedirect(base, base, "/api/v1/y"))
        assert.are.equal("https://books.test/api/v1/x", Url.safeRedirect(base, base, "https://books.test/api/v1/x"))
        assert.is_nil(Url.safeRedirect(base, base, "https://evil.test/steal"))
        local secure = "https://books.test/api/v1/x"
        assert.is_nil(Url.safeRedirect(secure, secure, "http://books.test/api/v1/x"))
    end)
end)

describe("Margin BookOrbit SSE parser", function()
    local function collect(chunks)
        local events = {}
        local parser = Sse.new(function(event) table.insert(events, event) end)
        for _, chunk in ipairs(chunks) do parser:feed(chunk) end
        parser:finish()
        return events
    end

    it("parses NestJS-style events", function()
        local events = collect({ 'id: 1\ndata: {"a":1}\n\nevent: provider-status\ndata: {"provider":"x"}\n\n' })
        assert.are.equal(2, #events)
        assert.are.equal("message", events[1].event)
        assert.are.equal('{"a":1}', events[1].data)
        assert.are.equal("1", events[1].id)
        assert.are.equal("provider-status", events[2].event)
    end)

    it("handles chunk boundaries anywhere, including inside CRLF", function()
        local text = 'data: one\r\n\r\ndata: two\r\ndata: lines\r\n\r\n: comment\r\ndata:three\r\n\r\n'
        local chunks = {}
        for index = 1, #text do table.insert(chunks, text:sub(index, index)) end
        local events = collect(chunks)
        assert.are.equal(3, #events)
        assert.are.equal("one", events[1].data)
        assert.are.equal("two\nlines", events[2].data)
        assert.are.equal("three", events[3].data)
    end)

    it("accepts bare CR line endings", function()
        local events = collect({ "data: a\r\rdata: b\r", "\r" })
        assert.are.equal(2, #events)
        assert.are.equal("b", events[2].data)
    end)

    it("drops an unterminated final event and blank-only blocks", function()
        local events = collect({ "\n\nevent: x\n\ndata: tail" })
        assert.are.equal(0, #events)
    end)

    it("stops when the handler returns false", function()
        local count = 0
        local parser = Sse.new(function() count = count + 1 return false end)
        assert.is_false(parser:feed("data: 1\n\ndata: 2\n\n"))
        assert.are.equal(1, count)
        assert.is_false(parser:feed("data: 3\n\n"))
    end)
end)
