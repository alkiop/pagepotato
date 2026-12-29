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

    it("puts the previous sign-in back when the attempt itself crashes", function()
        assert(Account.signIn(service, fields()))
        local before = service.config:credentials()
        service.auth.validateAll = function() error("boom") end
        assert.is_false(pcall(Account.signIn, service, fields({ ko_username = "bob" })))
        assert.are.same(before, service.config:credentials())
    end)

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
        assert.are.same({ "https://nas.tail1.ts.net", "http://nas.tail1.ts.net" }, Account.candidates("nas.tail1.ts.net"))
        assert.are.same({ "https://81.2.69.142" }, Account.candidates("81.2.69.142"))
        assert.are.same({ "https://[2001:db8::1]" }, Account.candidates("[2001:db8::1]"))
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

    it("never sends a sign-in unprotected over the internet", function()
        for _, sign_in in ipairs{ Account.signIn, Account.login } do
            local _, err = sign_in(service, fields({ server = "http://books.example.com", username = "ann", password = "x" }))
            assert.are.equal("server", err.field)
            assert.truthy(err.message:find("https://", 1, true))
        end
        assert.are.equal(0, #fake.requests)
    end)

    it("notices a number address with a part missing", function()
        local _, err = Account.login(service, { server = "10.0.2:8123", username = "ann", password = "x" })
        assert.truthy(err.message:find("missing a part", 1, true))
        assert.are.equal(0, #fake.requests)
    end)

    it("says so when the device is offline", function()
        service.ctx.network = { isOnline = function() return false end }
        fake:setOffline(true)
        local _, err = Account.login(service, { server = "nas", username = "ann", password = "x" })
        assert.are.equal("offline", err.reason)
    end)

    it("reads BookOrbit's provision file without running it", function()
        local key = ("0a"):rep(16)
        local function file(username, userkey)
            return '-- Generated by BookOrbit.\nreturn {\n    server_url = "https://b.example.com",\n    username = "' .. username
                .. '",\n    userkey = "' .. userkey .. '",\n    generated_at = "x",\n}\n'
        end
        assert.are.same({ server = "https://b.example.com", ko_username = [[a"n\n]], ko_userkey = key },
            Account.parseProvision(file([[a\"n\\n]], key)))
        assert.is_nil(Account.parseProvision(file("ann", "not a key")))
        assert.is_nil(Account.parseProvision(file("ann", ("z"):rep(32))))
        assert.is_nil(Account.parseProvision("os.exit()"))
    end)

    it("finds the sign-in file, potato.txt before the plugin", function()
        local provision = 'server_url = "https://zip"\nusername = "ann"\nuserkey = "' .. ("a"):rep(32) .. '"'
        local files = {}
        local fs = {
            list = function(_, dir)
                local names = {}
                for path in pairs(files) do
                    if path:match("^(.*)/") == dir then table.insert(names, path:match("[^/]*$")) end
                end
                return names
            end,
            read = function(_, path) return files[path] end,
        }
        local read_zip = Account.readZip
        finally(function() Account.readZip = read_zip end)
        Account.readZip = function(path) return files[path] ~= "" and files[path] or nil end

        local function find() return Account.findFile(fs, { "/top", "/top/Download" }) end
        local found, reason = find()
        assert.is_nil(found)
        assert.are.equal("none", reason)
        files["/top/bookorbit.koplugin.zip"] = ""
        files["/top/potato.txt.bak"] = "server=x\nkey=bok_x"
        assert.are.equal("unreadable", select(2, find()))
        files["/top/Download/bookorbit.koplugin (1).zip"] = provision
        assert.are.same({ path = "/top/Download/bookorbit.koplugin (1).zip", kind = "zip",
            fields = { server = "https://zip", ko_username = "ann", ko_userkey = ("a"):rep(32) } }, (find()))
        files["/top/potato.txt"] = "server=x"
        assert.are.equal("zip", find().kind)
        files["/top/Download/potato.txt"] = "server=https://txt\nkey=bok_x\nusername=ann\npassword=p"
        assert.are.equal("https://txt", find().fields.server)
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

    it("keeps what the last reader read out of the next one's account", function()
        assert(Account.signIn(service, fields()))
        service.store:ns("library").files = { ["9"] = { file_id = 9, book_id = 1, hash = "h" } }
        assert.is_nil(service.store:ns("account").since)
        assert(Account.signIn(service, fields({ ko_username = "bob" })))
        assert.are.same({}, service.delivery:entries())
        local asked
        assert(service.stats:upload({ hash = "h", read_events = function(watermark) asked = watermark return {} end }))
        assert.are.equal(service.ctx.clock.now(), asked)
        assert(Account.signIn(service, fields({ ko_username = "bob" })))
        assert.are.equal(asked, service.store:ns("account").since)
    end)

    it("names the reader by their login when BookOrbit has only spaces", function()
        key_answer.body.name = "  "
        assert(Account.signIn(service, fields()))
        assert.are.equal("reader", service.store:ns("account").name)
    end)
end)
