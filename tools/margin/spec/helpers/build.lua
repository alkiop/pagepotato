-- Builds a Margin BookOrbit service for specs: fake (or real) transport,
-- memory secrets, memory store, a controllable clock and a temp directory.

local Json = require("apps/margin/bookorbit/json")
local Secrets = require("apps/margin/bookorbit/secrets")
local Service = require("apps/margin/bookorbit/service")
local Store = require("apps/margin/bookorbit/store")
local Fs = require("apps/margin/bookorbit/fs")
local sha2 = require("ffi/sha2")

local Build = {}

Build.SERVER = "http://bookorbit.test"
Build.API_KEY = "bok_" .. string.rep("a", 49)
Build.KO_USER = "reader"
Build.KO_PASSWORD = "correct horse"

function Build.clock(start)
    local clock = { t = start or os.time({ year = 2026, month = 12, day = 18, hour = 12 }) }
    clock.now = function() return clock.t end
    clock.monotonic = function() return clock.t end
    clock.date = function(fmt, t) return os.date(fmt, t or clock.t) end
    clock.advance = function(seconds) clock.t = clock.t + seconds end
    return clock
end

function Build.tempdir()
    local base = os.getenv("TMPDIR") or "/tmp"
    local dir = string.format("%s/margin-spec-%d-%d", base, os.time(), math.random(1, 1e9))
    os.execute("mkdir -p '" .. dir .. "'")
    return dir
end

function Build.rmrf(dir)
    if dir and dir:match("margin%-spec%-") then os.execute("rm -rf '" .. dir .. "'") end
end

--- opts: transport (required), configured (default true), clock, store,
-- store_path, download_dir, network, policy, local_books.
function Build.service(opts)
    opts = opts or {}
    local json = Json.cjson()
    local fs = Fs.new()
    local clock = opts.clock or Build.clock()
    local store = opts.store or Store.new({ fs = fs, json = json, path = opts.store_path })
    local seq = 0
    local svc = Service.new({
        transport = opts.transport,
        json = json,
        md5 = sha2.md5,
        md5_stream = sha2.md5,
        secrets = opts.secrets or Secrets.memory(),
        store = store,
        fs = fs,
        clock = clock,
        rng = function(n) seq = seq + 1 return (seq % n) + 1 end,
        device_model = "Test Boox",
        download_dir = opts.download_dir,
        network = opts.network,
        policy = opts.policy,
        local_books = opts.local_books,
    })
    if opts.configured ~= false then
        assert(svc:setServer(opts.server or Build.SERVER))
        assert(svc:setCredentials({ api_key = Build.API_KEY, ko_username = Build.KO_USER, ko_password = Build.KO_PASSWORD }))
    end
    return svc, { json = json, fs = fs, clock = clock, store = store }
end

Build.CAPABILITIES = {
    "catalogBulkManifest", "catalogDashboardSections", "bookmarkSync", "readAloudDeliveryVariants",
    "readAloudDeliverySettings", "catalogListsV2", "catalogPublishedSort", "sidecarState",
    "annotationPendingBooks", "catalogBooksQuery",
}

--- Registers GET /koreader/plugin/version on a fake transport.
function Build.withCapabilities(fake, list)
    fake:on("GET", "/api/v1/koreader/plugin/version", function()
        return { status = 200, body = { pluginVersion = "2.6.3", serverVersion = "3.13.0", capabilities = list or Build.CAPABILITIES } }
    end)
    return fake
end

return Build
