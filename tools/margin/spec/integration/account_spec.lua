-- luacheck: std +busted
-- Signing in with a password or a file, against the mock server's account.
local Account = require("apps/margin/account")
local Build = require("helpers/build")
local Fs = require("apps/margin/bookorbit/fs")
local MockServer = require("helpers/mock_server")
local Transport = require("apps/margin/bookorbit/transport_luasocket")

describe("Signing in to the mock server", function()
    local server, svc, dir, sent, read_zip

    setup(function()
        server = MockServer.start()
        read_zip = Account.readZip
        Account.readZip = function(path, name)
            local pipe = io.popen(("unzip -p '%s' '%s' 2>/dev/null"):format(path, name))
            local text = pipe:read("*a")
            pipe:close()
            return text ~= "" and text or nil
        end
    end)
    teardown(function() server.stop(); Account.readZip = read_zip end)

    before_each(function()
        server.control("POST", "reset")
        dir = Build.tempdir()
        sent = {}
        local transport = Transport.new()
        svc = Build.service({
            transport = { request = function(_, req)
                table.insert(sent, req.method .. " " .. req.url:match("/api/v1(.*)$"))
                return transport:request(req)
            end },
            configured = false, download_dir = dir, store_path = dir .. "/store.json",
        })
    end)
    after_each(function() Build.rmrf(dir) end)

    local function account(change) server.control("POST", "account", change) end
    local function state() return server.control("GET", "state") end
    local function login(over, sync_password)
        local fields = { server = server.url, username = "Reader", password = "correct horse" }
        for k, v in pairs(over or {}) do fields[k] = v end
        return Account.login(svc, fields, sync_password)
    end

    it("turns one login into a key and the sync login the account has", function()
        local user = assert(login())
        assert.are.same({ name = "Ann Reader", username = "reader", changed = false }, user)
        assert(svc.catalog:books())
        assert(svc.requests:list())

        local after = state()
        assert.are.equal(0, after.openSessions)
        assert.are.equal("native", after.logins[1].clientKind)
        assert.are.equal(1, #after.keys)
        local key = after.keys[1]
        assert.are.equal("Potato on Test Boox", key.name)
        assert.are.equal("write", key.access)
        assert.are.equal(require("cjson").null, key.expiresInDays)
        assert.are.same({ "koreader_sync", "book_request_access" }, key.permissions)
        assert.are.equal(key.token, svc.config:credentials().api_key)

        local stored = Fs.new():read(dir .. "/store.json")
        for _, secret in ipairs{ "correct horse", "jwt.", key.token, svc.config:credentials().ko_key } do
            assert.is_nil(stored:find(secret, 1, true))
        end
        assert.is_false(Fs.new():exists(dir .. "/store.json.zip"))
    end)

    it("asks an administrator's key for no more than Potato uses", function()
        account({ superuser = true })
        assert(login())
        assert.are.same({ "koreader_sync", "book_request_access", "manage_book_requests", "book_request_self_fulfill" },
            state().keys[1].permissions)
    end)

    it("makes a sync login when there is none, under a free name", function()
        account({ sync = require("cjson").null, takenNames = { "reader", "reader-potato" } })
        assert(login())
        assert.truthy(state().syncUsername:match("^reader%-%x+$"))
        assert(svc.catalog:books())
    end)

    it("signs in an account that may not request books", function()
        account({ permissions = { "koreader_sync", "api_keys" } })
        assert.are.equal("Ann Reader", assert(login()).name)
        assert(svc.catalog:books())
    end)

    -- What BookOrbit's account is like, and what the reader is told.
    for name, case in pairs{
        ["passwords turned off"] = { { passwordLogin = false }, "password_login_off", "doesn't take passwords" },
        ["no right to make keys"] = { { permissions = { "koreader_sync" } }, "keys_not_allowed", "isn't allowed to make API keys" },
        ["keys turned off"] = { { keysEnabled = false }, "keys_not_allowed", "turned off" },
        ["too many keys"] = { { keyLimit = 0 }, "key_limit", "as many API keys" },
        ["keys that expire"] = { { keyDays = 90 }, "key_limit", "after 90 days" },
        ["no KOReader sync"] = { { permissions = { "api_keys", "book_request_access" } }, "no_sync_permission", "allow KOReader sync" },
        ["an old sync login"] = { { sync = { username = "reader", key = ("0"):rep(32), packable = false, enabled = true } },
            "need_sync_password", "Enter it once" },
        ["a locked account"] = { { locked = 600 }, "locked", "Wait 10 minutes" },
        ["a first password"] = { { defaultPassword = true }, "default_password", "Choose your own" },
        ["sync turned off"] = { { sync = { username = "reader", key = ("0"):rep(32), packable = true, enabled = false } }, nil, "Turn it on" },
    } do
        it("explains " .. name .. ", and leaves nothing behind", function()
            assert(login())
            local before, account_before = svc.config:credentials(), svc.store:ns("account")
            account(case[1])
            local user, err = login()
            assert.is_nil(user)
            assert.are.equal(case[2], err.reason)
            assert.is_nil(err.field)
            assert.truthy(err.message:find(case[3], 1, true), err.message)
            assert.are.same(before, svc.config:credentials())
            assert.are.equal(account_before, svc.store:ns("account"))
            local after = state()
            assert.are.equal(0, after.openSessions)
            for i, key in ipairs(after.keys) do assert.are.equal(i > 1, key.revoked) end -- the first is still in use
        end)
    end

    it("takes the sync password once when BookOrbit can't give it", function()
        account({ sync = { username = "old-login", key = require("ffi/sha2").md5("tea and toast"), packable = false, enabled = true } })
        local _, err = login(nil, "wrong")
        assert.are.equal("need_sync_password", err.reason)
        assert.truthy(err.message:find("didn't accept", 1, true))
        assert(login(nil, "tea and toast"))
        assert.are.equal("old-login", svc.config:credentials().ko_user)
    end)

    it("points at the password when it is wrong, and mentions other ways in only when there are some", function()
        local _, err = login({ password = "nope" })
        assert.are.equal("password", err.field)
        assert.is_nil(err.message:find("another service", 1, true))
        account({ singleSignOn = true })
        _, err = login({ password = "nope" })
        assert.truthy(err.message:find("another service", 1, true))
        assert.are.same({}, state().keys)
    end)

    it("gets the sync login with just an API key", function()
        local user = assert(Account.signIn(svc, { server = server.url, api_key = Build.API_KEY }))
        assert.are.equal("Ann Reader", user.name)
        assert(svc.catalog:books())
        server.control("POST", "permissions", { user = 1, permissions = { "book_request_access" } })
        local _, err = Account.signIn(svc, { server = server.url, api_key = Build.API_KEY })
        assert.are.equal("api_key", err.field)
        assert.are.equal("no_sync_permission", err.reason)
        account({ sync = { username = "reader", key = ("0"):rep(32), packable = false, enabled = true } })
        server.control("POST", "permissions", { user = 1, permissions = { "book_request_access", "koreader_sync" } })
        _, err = Account.signIn(svc, { server = server.url, api_key = Build.API_KEY })
        assert.are.equal("need_sync_password", err.reason)
    end)

    it("reads the library from BookOrbit's plugin file, without requests", function()
        local cookie = Build.service({ transport = Transport.new(), server = server.url })
        local zip = assert(cookie.http:request({
            path = "/koreader/plugin-package", query = { origin = server.url }, auth = "key", raw = true })).body
        local fs = Fs.new({ lfs = require("lfs") })
        fs:writeAtomic(dir .. "/bookorbit.koplugin (1).zip", zip)
        local found = assert(Account.findFile(fs, { "/nowhere", dir }))
        assert.are.equal("zip", found.kind)
        assert.are.equal(server.url, found.fields.server)

        assert(login()) -- an earlier sign-in, whose key must not stay
        local user = assert(Account.useFile(svc, found))
        assert.are.same({ name = "Ann Reader", username = "reader", changed = false, no_key = true }, user)
        assert.is_false(svc.config:hasKey())
        sent = {}
        assert(svc.delivery:downloadBook(1))
        local report = assert(svc.sync:sweep())
        assert.are.same({}, report.errors)
        assert.is_nil(table.concat(sent, "\n"):find("book-requests", 1, true))
        local _, err = svc.requests:list()
        assert.are.equal("not_configured", err.kind)

        account({ sync = { username = "reader", key = ("0"):rep(32), packable = true, enabled = true } })
        _, err = Account.useFile(svc, found)
        assert.truthy(err.message)
        assert.is_true(svc.config:hasKoreaderLogin())
    end)
end)
