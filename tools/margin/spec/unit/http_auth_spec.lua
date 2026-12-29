-- luacheck: std +busted
local Build = require("helpers/build")
local Errors = require("apps/margin/bookorbit/errors")
local FakeTransport = require("helpers/fake_transport")
local Secrets = require("apps/margin/bookorbit/secrets")

describe("Margin BookOrbit http and auth", function()
    local fake, svc

    before_each(function()
        fake = FakeTransport.new()
        Build.withCapabilities(fake)
        svc = Build.service({ transport = fake })
    end)

    it("sends the API key as a bearer token on key routes, and nothing else", function()
        fake:on("GET", "/api/v1/auth/me", function()
            return { status = 200, body = { id = 1, username = "ann", name = "Ann", permissions = { "book_request_access" } } }
        end)
        local user = assert(svc.auth:validateKey())
        assert.are.equal("Ann", user.name)
        local req = fake:last("GET", "/api/v1/auth/me")
        assert.are.equal("Bearer " .. Build.API_KEY, req.headers.authorization)
        assert.is_nil(req.headers["x-auth-user"])
        assert.is_nil(req.headers["x-api-key"])
    end)

    it("sends the KOReader login as x-auth-user and md5(password) on KOReader routes", function()
        fake:on("GET", "/api/v1/koreader/users/auth", function()
            return { status = 200, body = { authorized = "OK", username = "reader" } }
        end)
        assert(svc.auth:validateKoreader())
        local req = fake:last("GET", "/api/v1/koreader/users/auth")
        assert.are.equal("reader", req.headers["x-auth-user"])
        assert.are.equal(require("ffi/sha2").md5(Build.KO_PASSWORD), req.headers["x-auth-key"])
        assert.is_nil(req.headers.authorization)
    end)

    it("never keeps the plaintext password", function()
        local secrets = Secrets.memory()
        local s = Build.service({ transport = fake, secrets = secrets })
        assert.are_not.equal(Build.KO_PASSWORD, secrets:get("ko_key"))
        assert.are.equal(32, #secrets:get("ko_key"))
        local dumped = s.store.json:encode(s.store.data)
        assert.is_nil(dumped:find(Build.KO_PASSWORD, 1, true))
        assert.is_nil(dumped:find(Build.API_KEY, 1, true))
        assert.is_nil(dumped:find(secrets:get("ko_key"), 1, true))
    end)

    it("maps 401, sync disabled, 429 and API key codes to typed errors", function()
        fake:on("GET", "/api/v1/koreader/users/auth", function()
            return { status = 403, body = { statusCode = 403, message = "Sync is disabled" } }
        end)
        local _, err = svc.auth:validateKoreader()
        assert.are.equal("sync_disabled", err.kind)
        assert.is_true(Errors.isAuth(err))

        fake:replace("GET", "/api/v1/koreader/users/auth", function()
            return { status = 429, headers = { ["Retry-After"] = "42" }, body = { message = "Too many", retryAfterSeconds = 42 } }
        end)
        _, err = svc.auth:validateKoreader()
        assert.are.equal("rate_limited", err.kind)
        assert.are.equal(42, err.retry_after)
        assert.is_true(err.transient)

        fake:replace("GET", "/api/v1/koreader/users/auth", function()
            return { status = 401, body = { message = "Invalid credentials" } }
        end)
        _, err = svc.auth:validateKoreader()
        assert.are.equal("auth", err.kind)
        assert.is_false(err.transient)

        fake:on("GET", "/api/v1/auth/me", function()
            return { status = 403, body = { message = "read only", errorCode = "API_KEY_READ_ONLY" } }
        end)
        _, err = svc.auth:validateKey()
        assert.are.equal("api_key", err.kind)
        assert.are.equal("API_KEY_READ_ONLY", err.code)
    end)

    it("reports which credential failed and missing permissions in validateAll", function()
        fake:on("GET", "/api/v1/auth/me", function()
            return { status = 200, body = { id = 1, username = "ann", name = "Ann", permissions = {} } }
        end)
        fake:on("GET", "/api/v1/koreader/users/auth", function()
            return { status = 200, body = { authorized = "OK", username = "reader" } }
        end)
        local result = svc.auth:validateAll()
        assert.is_false(result.ok)
        assert.are.equal("forbidden", result.key_error.kind)
        assert.are.same({ "book_request_access" }, result.key.missing_permissions)
        assert.is_nil(result.koreader_error)
    end)

    it("refuses servers that lack required capabilities", function()
        local old = FakeTransport.new()
        Build.withCapabilities(old, { "catalogBulkManifest" })
        old:on("GET", "/api/v1/auth/me", function()
            return { status = 200, body = { name = "Ann", permissions = { "book_request_access" } } }
        end)
        old:on("GET", "/api/v1/koreader/users/auth", function()
            return { status = 200, body = { authorized = "OK" } }
        end)
        local s = Build.service({ transport = old })
        local result = s.auth:validateAll()
        assert.is_false(result.ok)
        assert.are.equal("unsupported", result.server_error.kind)
    end)

    it("sends the device identity headers to plugin/version", function()
        assert.is_true(svc.capabilities:supports("bookmarkSync"))
        local req = fake:last("GET", "/api/v1/koreader/plugin/version")
        assert.are.equal(svc:device().id, req.headers["x-bookorbit-device-id"])
        assert.are.equal("margin-0.1", req.headers["x-bookorbit-plugin-version"])
        assert.is_true(#svc:device().plugin_version <= 20)
    end)

    it("follows same-host redirects for GET and refuses cross-host ones", function()
        fake:on("GET", "/api/v1/health", function()
            return { status = 302, headers = { location = "/api/v1/health2" } }
        end)
        fake:on("GET", "/api/v1/health2", function() return { status = 200, body = { status = "ok" } } end)
        assert.are.equal("ok", svc.auth:health().status)
        fake:replace("GET", "/api/v1/health", function()
            return { status = 302, headers = { location = "https://evil.test/x" } }
        end)
        local _, err = svc.auth:health()
        assert.are.equal("unsafe_redirect", err.kind)
    end)

    it("reports transport failures as network or timeout errors", function()
        fake:setOffline(true)
        local _, err = svc.auth:validateKoreader()
        assert.are.equal("network", err.kind)
        assert.is_true(err.transient)
        fake:setOffline(false)
        fake:on("GET", "/api/v1/koreader/users/auth", function() return { transport_error = "timeout" } end)
        _, err = svc.auth:validateKoreader()
        assert.are.equal("timeout", err.kind)
    end)

    it("refuses to send requests without configuration", function()
        local s = Build.service({ transport = fake, configured = false })
        local _, err = s.auth:validateKey()
        assert.are.equal("not_configured", err.kind)
        assert.is_nil(s:setServer("not a url"))
        assert(s:setServer("http://bookorbit.test"))
        _, err = s.auth:validateKey()
        assert.are.equal("not_configured", err.kind)
        assert.are.equal(0, fake:count("GET", "/api/v1/auth/me"))
    end)

    it("keeps a stable device id and clears secrets on sign out", function()
        local id = svc:device().id
        assert.truthy(id:match("^[A-Za-z0-9_-]+$"))
        local again = Build.service({ transport = fake, store = svc.store })
        assert.are.equal(id, again:device().id)
        svc:signOut()
        assert.is_false(svc.config:hasKey())
        assert.is_false(svc.config:hasKoreaderLogin())
    end)
end)

describe("Margin BookOrbit LuaSocket transport", function()
    it("reports LuaSec's read timeout as a timeout", function()
        local http = { request = function() return nil, "wantread" end }
        local transport = require("apps/margin/bookorbit/transport_luasocket").new({ http = http })
        local response, err = transport:request({ url = "https://bookorbit.test/" })
        assert.is_nil(response)
        assert.are.equal("timeout", err)
    end)

    it("asks whether the server is there at first and after a silence, and only then", function()
        local now, answer, asked = 100, nil, {}
        local transport = require("apps/margin/bookorbit/transport_luasocket").new({
            clock = function() return now end,
            http = { request = function() return 1, 200, {} end },
            reach = function(origin) table.insert(asked, origin) return answer, "timeout" end,
        })
        local function get() return transport:request({ url = "https://bookorbit.test:8443/api?x=1" }) end
        local response, err = get()
        assert.is_nil(response)
        assert.are.equal("timeout", err)
        answer = true
        assert.are.equal(200, get().status)
        now = 120
        get()
        assert.are.same({ "https://bookorbit.test:8443", "https://bookorbit.test:8443" }, asked)
        now = 160
        get()
        assert.are.equal(3, #asked)
    end)
end)
