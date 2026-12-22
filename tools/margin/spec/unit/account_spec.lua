-- luacheck: std +busted
local Account = require("apps/margin/account")
local Build = require("helpers/build")
local FakeTransport = require("helpers/fake_transport")

describe("Margin account", function()
    local fake, service, key_answer, ko_answer

    before_each(function()
        key_answer = { status = 200, body = { name = "Ann Reader", permissions = { "book_request_access" } } }
        ko_answer = { status = 200, body = { authorized = "OK", username = "reader" } }
        fake = Build.withCapabilities(FakeTransport.new())
        fake:on("GET", "/api/v1/health", function(req)
            return req.url:match("^http://192") and { status = 200, body = { status = "ok" } }
                or { transport_error = "connection refused" }
        end)
        fake:on("GET", "/api/v1/auth/me", function() return key_answer end)
        fake:on("GET", "/api/v1/koreader/users/auth", function() return ko_answer end)
        service = Build.service({ transport = fake, configured = false })
    end)

    local function fields(over)
        local f = { server = "192.168.1.5:3000", api_key = Build.API_KEY, ko_username = "reader", ko_password = "correct horse" }
        for k, v in pairs(over or {}) do f[k] = v end
        return f
    end

    it("reads potato.txt in the shapes people write it", function()
        assert.are.same({ server = "https://b.example.com", api_key = "bok_x", ko_username = "ann", ko_password = "a = b" },
            Account.parseFile("\239\187\191server = https://b.example.com\r\n# note\r\nKEY=bok_x\r\nusername=ann\r\npassword= a = b \r\n"))
        assert.are.same({ server = "x" }, Account.parseFile("server=x\nkey=\nother=1"))
        assert.is_nil(Account.parseFile("hello"))
    end)

    it("only guesses plain http for local addresses", function()
        assert.are.same({ "https://books.example.com" }, Account.candidates(" books.example.com "))
        assert.are.same({ "https://192.168.1.5:3000", "http://192.168.1.5:3000" }, Account.candidates("192.168.1.5:3000"))
        assert.are.same({ "https://nas", "http://nas" }, Account.candidates("nas"))
        assert.are.same({ "http://books.example.com" }, Account.candidates("http://books.example.com"))
    end)

    it("signs in and names the reader", function()
        local user = assert(Account.signIn(service, fields()))
        assert.are.equal("Ann Reader", user.name)
        assert.is_false(user.changed)
        assert.are.equal("http://192.168.1.5:3000/api/v1", service.config:serverUrl())
        assert.are.equal("Ann Reader", service.store:ns("account").name)
    end)

    it("points at the wrong field and keeps the previous sign-in", function()
        assert(Account.signIn(service, fields()))
        local before = service.config:credentials()
        local function wrong(over)
            local ok, err = Account.signIn(service, fields(over))
            assert.is_nil(ok)
            assert.are.same(before, service.config:credentials())
            return err.field
        end
        assert.are.equal("server", wrong({ server = "10.0.0.9" }))
        assert.are.equal("server", wrong({ server = "ftp://x" }))
        assert.are.equal("ko_password", wrong({ ko_password = "" }))
        assert.are.equal("api_key", wrong({ api_key = "nope" }))
        key_answer = { status = 401, body = {} }
        assert.are.equal("api_key", wrong({ api_key = "bok_wrong" }))
        key_answer = { status = 200, body = { name = "Ann", permissions = {} } }
        assert.are.equal("api_key", wrong())
        fake:on("POST", "/api/v1/book%-requests/availability", function()
            return { status = 403, body = { message = "This API key is read-only", errorCode = "API_KEY_READ_ONLY" } }
        end)
        key_answer = { status = 200, body = { name = "Ann", permissions = { "book_request_access" } } }
        assert.are.equal("api_key", wrong())
        fake:replace("POST", "/api/v1/book%-requests/availability", function() return { status = 200, body = { {} } } end)
        key_answer = { status = 200, body = { name = "Ann", permissions = { "book_request_access" } } }
        ko_answer = { status = 401, body = {} }
        assert.are.equal("ko_password", wrong({ ko_password = "wrong" }))
    end)

    it("never sends credentials to an address that is not BookOrbit", function()
        assert.is_nil((Account.signIn(service, fields({ server = "10.0.0.9" }))))
        assert.are.equal(0, fake:count("GET", "/api/v1/auth/me"))
        assert.is_false(service.config:hasKey())
    end)

    it("drops queued changes only when the account changes", function()
        assert(Account.signIn(service, fields()))
        service.outbox:enqueue("progress", "progress:x", { timestamp = 1 })
        assert.is_false(assert(Account.signIn(service, fields())).changed)
        assert.are.equal(1, (service.outbox:count()))
        assert.is_true(assert(Account.signIn(service, fields({ ko_username = "bob" }))).changed)
        assert.are.equal(0, (service.outbox:count()))
    end)
end)
